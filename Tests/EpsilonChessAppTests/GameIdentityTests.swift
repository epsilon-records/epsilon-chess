#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class GameIdentityTests: XCTestCase {
    @MainActor
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let clock = AppSettings.shared.timeControl
        AppSettings.shared.timeControl = nil
        defer {
            AppSettings.shared.timeControl = clock
            defaults.removePersistentDomain(forName: suite)
        }
        try body(defaults)
    }

    @MainActor
    private func play(_ model: GameModel, _ moves: [String]) throws {
        for uci in moves { model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci })) }
    }

    @MainActor
    func testIdenticalLocalGamesAreBothArchived() async throws {
        try withDefaults { defaults in
            let model = GameModel(competitive: false, defaults: defaults)
            for _ in 0..<2 {
                model.newLocalGame()
                try play(model, ["f2f3", "e7e5", "g2g4", "d8h4"])
                XCTAssertEqual(model.result?.kind, "checkmate")
            }
            let games = GameModel(competitive: false, defaults: defaults).archivedGames
            XCTAssertEqual(games.count, 2)
            XCTAssertEqual(games.first?.pgn, games.last?.pgn)
        }
    }

    @MainActor
    func testSameImportFinishedTwiceKeepsBothButCompletedImportDoesNotRepeat() async throws {
        try withDefaults { defaults in
            let source = "[Event \"Casual\"]\n[Date \"2024.01.01\"]\n\n1. e4 e5 *"
            for relaunch in [false, true] {
                var model = GameModel(competitive: false, defaults: defaults)
                try model.importPGN(read: { source }, confirm: { true })
                if relaunch { model = GameModel(competitive: false, defaults: defaults) }
                model.resign()
                XCTAssertTrue(model.isCurrentGameSaved)
            }
            let model = GameModel(competitive: false, defaults: defaults)
            XCTAssertEqual(model.archivedGames.count, 2)
            let finished = try XCTUnwrap(model.archivedGames.first).pgn
            XCTAssertEqual(model.archivedGames.last?.pgn, finished)
            for _ in 0..<2 { try model.importPGN(read: { finished }, confirm: { true }) }
            XCTAssertEqual(model.archivedGames.count, 2)
        }
    }

    @MainActor
    func testFinishedGameIsArchivedWhenSavingContinuesWithoutRecoveryFile() async throws {
        try withDefaults { defaults in
            // A folder at the file location makes the recovery file unusable.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let model = GameModel(competitive: false, defaults: defaults, recoveryURL: folder)
            model.newLocalGame()
            try play(model, ["f2f3", "e7e5", "g2g4", "d8h4"])
            XCTAssertFalse(model.isCurrentGameSaved)
            XCTAssertTrue(model.archivedGames.isEmpty)
            model.continueWithoutRecovery()
            XCTAssertTrue(model.isCurrentGameSaved)
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).archivedGames.count, 1)
        }
    }
}
#endif
