#if DEBUG && os(macOS)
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
        func launch() async throws -> Process {
            XCTAssertTrue(model.startEngineMatch(config))
            for _ in 0..<200 {
                if let child = model.runningEngineProcess, child.isRunning, child.executableURL?.path == fish.path {
                    return child
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw EngineCheckError(message: "Stockfish process never attached")
        }

        model.newLocalGame()
        model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "d2d4" }))
        XCTAssertEqual(model.record.moves.map(\.uci), ["d2d4"])
        let beforeStop = model.position
        let stoppedChild = try await launch()
        model.requestMatchStop { false }
        XCTAssertTrue(model.isEngineMatchRunning)
        model.requestMatchStop { true }
        XCTAssertEqual(model.position, beforeStop)
        XCTAssertEqual(GameModel(competitive: false, defaults: defaults).position, beforeStop)
        let stopped = model.position
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(stoppedChild.isRunning)
        XCTAssertFalse(model.isEngineMatchRunning)
        XCTAssertEqual(model.position, stopped)
        print("Stop ended Stockfish and rejected a late reply")

        model.newLocalGame()
        model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e2e4" }))
        XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4"])
        let previous = model.position
        let child = try await launch()
        guard child.isRunning, child.processIdentifier > 1 else { return XCTFail("Stockfish exited early") }
        XCTAssertEqual(kill(child.processIdentifier, SIGKILL), 0)
        for _ in 0..<100 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(model.isEngineMatchRunning)
        XCTAssertTrue(model.engineMatchError?.contains("failed") == true)
        XCTAssertEqual(model.position, previous)
        XCTAssertEqual(GameModel(competitive: false, defaults: defaults).position, previous)
        print("Stockfish crash preserved the earlier game after 1.e4")

        XCTAssertTrue(model.startEngineMatch(config))
        let deadline = Date().addingTimeInterval(300)
        while model.isEngineMatchRunning && Date() < deadline { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertNil(model.engineMatchError)
        XCTAssertEqual(model.engineMatchProgress, 2)
        let report = try XCTUnwrap(model.latestEngineMatchReport)
        XCTAssertEqual(report.games.map(\.firstEngineColor), ["White", "Black"])
        for game in report.games {
            let imported = try PGNImporter.importGame(game.pgn)
            XCTAssertEqual(imported.headers[game.firstEngineColor], name)
            XCTAssertEqual(imported.headers[game.firstEngineColor == "White" ? "Black" : "White"], "Epsilon Engine")
            XCTAssertEqual(imported.resultToken, game.resultCode)
            XCTAssertGreaterThanOrEqual(imported.game.moves.count, 2)
            XCTAssertTrue(model.archivedGames.contains { $0.id == game.id })
            XCTAssertTrue(["1-0", "0-1", "1/2-1/2"].contains(game.resultCode))
            print(game.pgn)
            if let dir = ProcessInfo.processInfo.environment["MATCH_PGN_DIR"] {
                let folder = URL(fileURLWithPath: dir)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try game.pgn.write(
                    to: folder.appending(path: "game-\(game.gameNumber).pgn"), atomically: true, encoding: .utf8)
            }
        }
    }
}
#endif
