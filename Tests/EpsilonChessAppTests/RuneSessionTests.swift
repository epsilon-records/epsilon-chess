#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class RuneSessionTests: XCTestCase {
    @MainActor
    func testBoardPremoveReplayAndPGN() async throws {
        let settings = AppSettings.shared
        let saved = (settings.enablePremoves, settings.confirmMove, settings.soundsEnabled, settings.learnOpeningMoves)
        defer { (settings.enablePremoves, settings.confirmMove, settings.soundsEnabled, settings.learnOpeningMoves) = saved }
        settings.enablePremoves = true
        settings.confirmMove = false
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false
        var replies: [GameModel.ReplyHandler] = []
        let game = GameModel(competitive: true, record: GameRecord(), human: .black) {
            replies.append($0)
        }
        let session = RuneSession(game)
        session.dispatch("e7")
        session.dispatch("e5")
        XCTAssertEqual(game.premove?.uci, "e7e5")
        let reply = try XCTUnwrap(replies.first)
        let move = try XCTUnwrap(game.position.legalMoves().first { $0.uci == "e2e4" })
        reply(Decision(move: move, san: "e4", source: .quiet, summary: "", notes: [], line: "", evaluation: nil))
        XCTAssertEqual(game.record.sanMoves, ["e4", "e5"])
        let imported = try PGNImporter.importGame(game.annotatedPGN)
        XCTAssertEqual(imported.game.sanMoves, ["e4", "e5"])
        try checkReplay(imported.game)
    }

    @MainActor
    private func checkReplay(_ record: GameRecord) throws {
        let game = GameModel(competitive: false, record: record)
        let session = RuneSession(game)
        session.dispatch("First")
        XCTAssertEqual(game.position.fen, Position.startFEN)
        session.dispatch("Next")
        XCTAssertEqual(game.reviewPly, 1)
        session.dispatch("Live")
        XCTAssertNil(game.reviewPly)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: session.snapshot()) as? [String: Any])
        let pieces = try XCTUnwrap(json["pieces"] as? [String])
        XCTAssertEqual(pieces.count, 64)
        XCTAssertEqual(pieces[Sq.parse("e5")!], "Black pawn")
    }

    @MainActor
    func testFallbackToRuneAndBackThroughSharedStorage() async throws {
        let defaults = UserDefaults.standard
        let keys = ["savedCurrentGame", "interruptedMatch.v1", "archivedGames.v1"]
        let original = keys.map { defaults.object(forKey: $0) }
        let settings = AppSettings.shared
        let saved = (settings.confirmMove, settings.timeControlCode, settings.soundsEnabled, settings.learnOpeningMoves)
        defer {
            for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
            (settings.confirmMove, settings.timeControlCode, settings.soundsEnabled, settings.learnOpeningMoves) = saved
        }
        for key in keys { defaults.removeObject(forKey: key) }
        settings.confirmMove = false
        settings.timeControl = nil
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false

        let fallback = GameModel(competitive: false)
        fallback.newLocalGame()
        fallback.tap(try XCTUnwrap(Sq.parse("e2")))
        fallback.tap(try XCTUnwrap(Sq.parse("e4")))

        let rune = RuneSession(GameModel(competitive: false))
        XCTAssertEqual(rune.game.position.fen, fallback.position.fen)
        XCTAssertTrue(rune.game.isLocalTwoPlayer)
        rune.dispatch("drop e7e4")
        XCTAssertEqual(rune.game.record.sanMoves, ["e4"])
        rune.dispatch("drop e7e5")
        XCTAssertEqual(rune.game.record.sanMoves, ["e4", "e5"])
        let active = try XCTUnwrap(defaults.data(forKey: "savedCurrentGame"))
        rune.importText("1. e5 *", fen: false)
        rune.importText("bad FEN", fen: true)
        XCTAssertEqual(defaults.data(forKey: "savedCurrentGame"), active)
        let resumed = GameModel(competitive: false)
        XCTAssertEqual(resumed.position.fen, rune.game.position.fen)
        XCTAssertEqual(resumed.record.sanMoves, ["e4", "e5"])
        XCTAssertTrue(resumed.isLocalTwoPlayer)
        XCTAssertEqual(defaults.object(forKey: "archivedGames.v1") as? Data, nil)
    }

    @MainActor
    func testRejectIllegalAndConfirmLegal() async throws {
        let settings = AppSettings.shared
        let saved = settings.confirmMove
        defer { settings.confirmMove = saved }
        settings.confirmMove = true
        let game = GameModel(competitive: true, record: GameRecord())
        let session = RuneSession(game)
        session.dispatch("e2")
        XCTAssertEqual(game.legalTargets, Set([Sq.parse("e3")!, Sq.parse("e4")!]))
        session.dispatch("e5")
        XCTAssertNil(game.pendingMove)
        session.dispatch("Cancel")
        session.dispatch("e2")
        session.dispatch("e4")
        XCTAssertEqual(game.pendingMove?.uci, "e2e4")
        session.dispatch("Cancel")
        XCTAssertNil(game.pendingMove)
        XCTAssertTrue(game.record.moves.isEmpty)
    }
}
#endif
