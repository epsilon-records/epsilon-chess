#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

@MainActor
final class RealMatchTests: XCTestCase {
    func testStockfishPairStopAndCrash() async throws {
        guard let archive = ProcessInfo.processInfo.environment["STOCKFISH_ARCHIVE"] else {
            throw XCTSkip("Set STOCKFISH_ARCHIVE to the pinned universal tarball")
        }
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appending(path: id)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let keys = ["engineMatchSettings.v1", "engineMatchReports.v1"]
        let original = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: id)
            for (key, value) in zip(keys, original) { UserDefaults.standard.set(value, forKey: key) }
        }
        let fish = try Stockfish.install(URL(fileURLWithPath: archive), into: root)
        let name = try await EngineCheck.name(path: fish.path)
        XCTAssertTrue(name.hasPrefix("Stockfish 19"))
        let model = GameModel(competitive: false, defaults: defaults)
        defer { model.stopEngineMatch() }
        var config = EngineMatchSettings.defaults()
        config.minutes = 1
        config.increment = 0
        config.useOpeningBook = false
        config.firstEngine = EngineMatchSide(choice: .external, executablePath: fish.path, reportedName: name)
        XCTAssertTrue(model.startEngineMatch(config))
        try await Task.sleep(for: .milliseconds(100))
        model.stopEngineMatch()
        let stopped = model.position
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(model.isEngineMatchRunning)
        XCTAssertEqual(model.position, stopped)

        let wrapper = root.appending(path: "launch")
        let marker = root.appending(path: "pid")
        try "#!/bin/sh\necho $$ > '(marker.path)'\nexec '(fish.path)'\n".write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        config.firstEngine.use(wrapper.path)
        XCTAssertTrue(model.startEngineMatch(config))
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: marker.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pid = try XCTUnwrap(Int32(try String(contentsOf: marker).trimmingCharacters(in: .whitespacesAndNewlines)))
        guard pid > 1 else { return XCTFail("Missing child PID") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(kill(pid, SIGKILL), 0)
        for _ in 0..<100 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(model.isEngineMatchRunning)
        XCTAssertTrue(model.engineMatchError?.contains("failed") == true)
        XCTAssertEqual(model.position, .start)

        config.firstEngine = EngineMatchSide(choice: .external, executablePath: fish.path, reportedName: name)
        XCTAssertTrue(model.startEngineMatch(config))
        let deadline = Date().addingTimeInterval(300)
        while model.isEngineMatchRunning && Date() < deadline { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertNil(model.engineMatchError)
        XCTAssertEqual(model.engineMatchProgress, 2)
        let report = try XCTUnwrap(model.latestEngineMatchReport)
        XCTAssertEqual(report.games.map(\.firstEngineColor), ["White", "Black"])
        for game in report.games {
            XCTAssertTrue(game.pgn.contains(name))
            XCTAssertTrue(game.pgn.contains("Epsilon Engine"))
            XCTAssertTrue(game.pgn.contains("1."))
            XCTAssertTrue(["1-0", "0-1", "1/2-1/2"].contains(game.resultCode))
            print(game.pgn)
        }
    }
}
#endif
