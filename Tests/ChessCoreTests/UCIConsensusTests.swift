#if os(macOS)
import Darwin
import XCTest
@testable import ChessCore

final class UCIConsensusTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let limits = SearchLimits(maxDepth: 3, timeLimit: nil)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func engine(_ name: String, timeout: Double = 4, startup: String = ":",
                        output: String) throws -> UCIConsensusEngine {
        let url = directory.appendingPathComponent(name)
        let script = """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        echo $$ > "\(name).pid"
        \(startup)
        while read -r command; do
          case "$command" in
            uci) echo uciok ;;
            isready) echo readyok ;;
            position*) echo "$command" > "\(name).position" ;;
            'go depth 3')
              \(output)
              ;;
          esac
        done
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return UCIConsensusEngine(id: name, executable: url, timeout: timeout)
    }

    private func read(_ file: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testParallelBlackScoresAndInputOrder() async throws {
        let position = try XCTUnwrap(Position(fen: "4k3/8/8/8/8/8/4P3/4K3 b - - 0 1"))
        let a = try engine("a", output: """
            while [ ! -f b.position ]; do sleep 0.02; done
            echo info score cp 125 pv e8d8
            echo info multipv 2 score cp 999 pv e8d8
            echo bestmove e8d8
            """)
        let b = try engine("b", output: """
            while [ ! -f a.position ]; do sleep 0.02; done
            echo info score cp -25 pv e8d8
            echo bestmove e8d8
            """)
        let result = await EngineConsensus.analyze(position: position, engines: [a, b], limits: limits)
        XCTAssertEqual(try read("a.position"), "position \(position.command)")
        XCTAssertEqual(result.opinions.map(\.engineID), ["a", "b"])
        XCTAssertEqual(result.whiteScores, ["a": -1.25, "b": 0.25])
        XCTAssertEqual(result.whiteScoreSpread, 1.5)
        XCTAssertEqual(result.agreement, 1)
    }

    func testTimeoutMalformedAndIllegalLeaveOnlyIndependentVote() async throws {
        let stall = "trap '' TERM; exec sleep 15"
        let engines = try [
            engine("start", timeout: 1, startup: stall, output: ":"),
            engine("search", timeout: 1, output: stall),
            engine("bad", output: "echo bestmove; exit 0"),
            engine("illegal", output: "echo bestmove e2e5"),
            engine("good", output: "echo info score cp NaN pv e2e4; echo bestmove e2e4")
        ]
        let clock = ContinuousClock()
        let start = clock.now
        let result = await EngineConsensus.analyze(position: .start, engines: engines, limits: limits)
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(10))
        XCTAssertEqual(result.moveVotes, ["e2e4": 1])
        XCTAssertTrue(result.whiteScores.isEmpty)
        XCTAssertNil(result.agreement)
        for engine in engines {
            let pid = try XCTUnwrap(Int32(try read(engine.id + ".pid")))
            XCTAssertEqual(kill(pid, 0), -1)
            XCTAssertEqual(errno, ESRCH)
        }
    }

    func testSerialBoundAndDuplicateExclusionBeforeLaunch() async throws {
        let a = try engine("a", output: "test ! -f b.pid || exit 1; echo bestmove e2e4")
        let b = try engine("b", output: "test -f a.position || exit 1; echo bestmove d2d4")
        let c = try engine("c", output: "echo bestmove e2e4")
        let d = try engine("d", output: "exit 1")
        let duplicate = UCIConsensusEngine(id: "c", executable: d.executable, timeout: 1)
        let alias = UCIConsensusEngine(id: "alias", executable: d.executable, timeout: 1)
        let result = await EngineConsensus.analyze(position: .start, engines: [a, b, c, duplicate, alias],
                                                   limits: limits, parallelism: 1)
        XCTAssertEqual(result.moveVotes, ["e2e4": 1, "d2d4": 1])
        XCTAssertThrowsError(try read("c.pid"))
        XCTAssertThrowsError(try read("d.pid"))
    }
}
#endif
