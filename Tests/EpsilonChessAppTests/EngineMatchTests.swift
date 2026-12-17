#if os(macOS)
import ChessCore
import Foundation
import XCTest
@testable import EpsilonChessApp

final class EngineMatchTests: XCTestCase {
    func testCancellationBeforeProcessAttachmentTerminatesLateLaunch() throws {
        let token = EngineCancellationToken()
        token.cancel()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        let input = Pipe()
        process.standardInput = input
        let exited = expectation(description: "Late UCI process exits")
        process.terminationHandler = { _ in exited.fulfill() }
        try process.run()
        defer {
            token.detach(process)
            try? input.fileHandleForWriting.close()
        }
        token.attach(process)
        wait(for: [exited], timeout: 3)
    }

    @MainActor
    private func withMatch(illegal: Bool = false, library: [ArchivedGame] = [], check: (GameModel) async throws -> Void) async throws {
        let defaults = UserDefaults.standard
        let keys = ["savedCurrentGame", "engineMatchSettings.v1", "engineMatchReports.v1", "archivedGames.v1"]
        let saved = keys.map { defaults.object(forKey: $0) }
        keys.forEach { defaults.removeObject(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }

        defaults.set(try JSONEncoder().encode(library), forKey: "archivedGames.v1")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let script = """
        #!/bin/sh
        while read -r line; do
          case "$line" in
            uci) echo uciok ;;
            isready) echo readyok ;;
            position*g2g4) move=d8h4 ;;
            position*e7e5) move=g2g4 ;;
            position*f2f3) move=e7e5 ;;
            position*) move=\(illegal ? "e2e5" : "f2f3") ;;
            go*) echo "bestmove $move" ;;
            quit) exit ;;
          esac
        done
        """
        try script.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        var settings = EngineMatchSettings.defaults()
        settings.firstEngine = EngineMatchSide(choice: .external, executablePath: file.path)
        let second = file.appendingPathExtension("second")
        try FileManager.default.copyItem(at: file, to: second)
        defer { try? FileManager.default.removeItem(at: second) }
        settings.secondEngine = EngineMatchSide(choice: .external, executablePath: second.path)
        let model = GameModel()
        XCTAssertTrue(model.startEngineMatch(settings))
        defer { model.stopEngineMatch() }
        try await check(model)
    }

    @MainActor
    func testStopRejectsStaleMoveAndKeepsLocalClockTicking() async throws {
        try await withMatch { model in
            let move = try XCTUnwrap(model.position.legalMoves().first)
            model.play(move)
            XCTAssertTrue(model.record.moves.isEmpty)
            model.stopEngineMatch()
            XCTAssertTrue(model.isLocalTwoPlayer)
            model.play(move)
            let reply = try XCTUnwrap(model.position.legalMoves().first)
            model.tap(reply.from)
            XCTAssertEqual(model.selected, reply.from)
            model.play(reply)
            let before = try XCTUnwrap(model.timeLeft(.white))
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertLessThan(try XCTUnwrap(model.timeLeft(.white)), before)
            XCTAssertEqual(model.record.moves.count, 2)
            model.newLocalGame()
        }
    }

    @MainActor
    func testIllegalBestMoveStopsWithoutFallback() async throws {
        try await withMatch(illegal: true) { model in
            for _ in 0..<100 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertFalse(model.isEngineMatchRunning)
            XCTAssertNotNil(model.engineMatchError)
            XCTAssertTrue(model.record.moves.isEmpty)
            XCTAssertTrue(model.engineMatchReports.isEmpty)
            model.newLocalGame()
        }
    }

    @MainActor
    func testPairedCheckmatesArchiveOncePerGame() async throws {
        let library = (0..<200).map {
            ArchivedGame(id: "ordinary-\($0)", playedAt: .distantPast, result: "draw", timeControl: nil, pgn: "")
        }
        try await withMatch(library: library) { model in
            for _ in 0..<200 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            let report = try XCTUnwrap(model.latestEngineMatchReport)
            XCTAssertEqual(report.games.map { $0.resultCode }, ["0-1", "0-1"])
            XCTAssertEqual(report.firstEngineWins, 1)
            XCTAssertEqual(report.secondEngineWins, 1)
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertFalse(model.isEngineMatchRunning)
            let final = try PGNImporter.importGame(model.annotatedPGN)
            XCTAssertEqual(final.headers["Event"], "Epsilon Chess Engine Match")
            XCTAssertEqual(final.headers["White"], report.settings.secondEngine.name)
            XCTAssertEqual(final.headers["Black"], report.settings.firstEngine.name)
            XCTAssertNotEqual(final.headers["White"], final.headers["Black"])

            let ids = model.archivedGames.map(\.id)
            XCTAssertEqual(Set(ids).count, 202)
            XCTAssertTrue(Set(library.map(\.id)).isSubset(of: Set(ids)))
            let matches = model.archivedGames.filter(\.isMatch)
            XCTAssertEqual(matches.count, 2)
            let stored = UserDefaults.standard.data(forKey: "archivedGames.v1")
            model.newLocalGame()
            XCTAssertEqual(try PGNImporter.importGame(model.annotatedPGN).headers["White"], "White")
            for entry in matches {
                model.loadArchivedGame(entry)
                XCTAssertEqual(model.result?.kind, "checkmate")
                let original = try PGNImporter.importGame(entry.pgn)
                XCTAssertEqual(try PGNImporter.importGame(model.annotatedPGN).headers["White"], original.headers["White"])
                XCTAssertEqual(model.archivedGames.map(\.id), ids)
                XCTAssertEqual(UserDefaults.standard.data(forKey: "archivedGames.v1"), stored)
            }
        }
    }

    @MainActor
    func testLegacyMatchTimeoutIsTerminalWhenReopened() async throws {
        try await withMatch { model in
            var game = GameRecord()
            game.flagFell(.white)
            let entry = ArchivedGame(id: UUID().uuidString, playedAt: Date(), result: "Timeout",
                                     timeControl: nil, pgn: game.exportPGN())
            model.loadArchivedGame(entry)
            XCTAssertEqual(model.result, game.result)
            XCTAssertFalse(model.isHumanTurn)
            XCTAssertTrue(model.archivedGames.isEmpty)
        }
    }
}
#endif
