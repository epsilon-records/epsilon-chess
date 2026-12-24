#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class BoardEditorTests: XCTestCase {
    func testNativeRoundTrips() throws {
        for fen in [
            Position.startFEN, "r3k2r/8/8/8/8/8/8/R3K2R b Kq - 17 42",
            "4k3/8/8/3Pp3/8/8/8/4K3 w - e6 0 2", "4k3/8/8/8/4P3/8/8/4K3 b - e3 0 1",
        ] {
            let position = try XCTUnwrap(Position(fen: fen))
            let draft = PositionDraft(position)
            XCTAssertEqual(draft.fen, fen)
            let validated = try draft.validate().get()
            XCTAssertEqual(validated.fen, fen)
            XCTAssertEqual(validated.legalMoves(), position.legalMoves())
        }
    }

    func testMaximumCountersRoundTripAndUndo() throws {
        let start = try XCTUnwrap(Position(fen: "7k/8/8/8/8/8/8/R6K b - - 0 65534"))
        var game = GameRecord(start: start)
        let move = try XCTUnwrap(game.current.legalMoves().first { $0.uci == "h8g8" })
        XCTAssertTrue(game.play(move))
        var draft = PositionDraft(game.current)
        XCTAssertEqual(try draft.validate().get().fen, "6k1/8/8/8/8/8/8/R6K w - - 1 65535")
        game.undo()
        XCTAssertEqual(try PositionDraft(game.current).validate().get().fen, start.fen)

        draft.halfmove = 65535
        XCTAssertEqual(try draft.validate().get().fen, "6k1/8/8/8/8/8/8/R6K w - - 65535 65535")
        for (half, full) in [(-1, 1), (0, 0), (65536, 1), (0, 65536)] {
            draft.halfmove = half
            draft.fullmove = full
            XCTAssertThrowsError(try draft.validate().get())
        }
    }

    func testUnsafeDraftNeverBecomesPlayable() throws {
        var draft = PositionDraft(.start)
        draft.place(nil, at: 7)
        XCTAssertThrowsError(try draft.validate().get())
        draft.clear()
        XCTAssertThrowsError(try draft.validate().get())
        draft.place(Piece(.king, .white), at: 4)
        draft.place(Piece(.king, .black), at: 12)
        XCTAssertThrowsError(try draft.validate().get())
        draft.place(nil, at: 12)
        draft.place(Piece(.king, .black), at: 60)
        draft.place(Piece(.pawn, .black), at: 56)
        XCTAssertThrowsError(try draft.validate().get())
        draft.place(nil, at: 56)
        draft.place(Piece(.rook, .white), at: 52)
        XCTAssertThrowsError(try draft.validate().get())
        draft.turn = .black
        XCTAssertTrue(try draft.validate().get().isInCheck)
        draft.target = "a3"
        XCTAssertThrowsError(try draft.validate().get())
    }

    @MainActor
    func testCancelInvalidAndConfirmedReplacementFromReview() async throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "savedCurrentGame")
        let settings = AppSettings.shared
        let control = settings.timeControl
        defer { settings.timeControl = control }
        settings.timeControl = nil
        defer { defaults.set(saved, forKey: "savedCurrentGame") }
        var record = GameRecord()
        XCTAssertTrue(record.play(try XCTUnwrap(record.current.legalMoves().first { $0.uci == "e2e4" })))
        let model = GameModel(competitive: false, record: record)
        model.reviewMove(0)
        let session = try XCTUnwrap(model.editorSession)
        XCTAssertEqual(session.position.fen, Position.startFEN)
        var draft = PositionDraft(session.position)
        draft.turn = .black
        XCTAssertFalse(model.playDraft(draft, session: session, confirmed: false))
        var invalid = draft
        invalid.clear()
        XCTAssertFalse(model.playDraft(invalid, session: session, confirmed: true))
        XCTAssertEqual(model.record.current, record.current)
        XCTAssertEqual(model.reviewPly, 0)
        XCTAssertTrue(model.playDraft(draft, session: session, confirmed: true))
        XCTAssertEqual(model.record.start.fen, draft.fen)
        XCTAssertTrue(model.record.moves.isEmpty)
        XCTAssertNil(model.reviewPly)
        XCTAssertEqual(model.humanColor, .black)
        XCTAssertFalse(model.playDraft(draft, session: session, confirmed: true))
    }

    @MainActor
    func testConfirmationBetweenClockTicks() async throws {
        let defaults = UserDefaults.standard
        let keys = ["savedCurrentGame", "interruptedMatch.v1", "archivedGames.v1", "archivedGames.v2"]
        let saved = keys.map { defaults.object(forKey: $0) }
        let settings = AppSettings.shared
        let control = settings.timeControl
        let sounds = settings.soundsEnabled
        defer {
            settings.timeControl = control
            settings.soundsEnabled = sounds
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        settings.soundsEnabled = false
        let draft = PositionDraft(.start)
        for offset in [-0.001, 0.0, 0.001] {
            settings.timeControl = TimeControl(minutes: 1)
            let model = GameModel(competitive: false, record: GameRecord())
            model.newLocalGame()
            XCTAssertTrue(
                model.loadExplorerVariation(
                    startFEN: Position.startFEN,
                    prefixMoves: [], continuationMoves: ["e2e4", "e7e5"]))
            XCTAssertTrue(model.promoteExplorerVariation())
            let stale = try XCTUnwrap(model.editorSession)
            // Restart the same line. A late confirmation must neither replace
            // this new game nor adjudicate it using the earlier session.
            XCTAssertTrue(model.promoteExplorerVariation())
            let session = try XCTUnwrap(model.editorSession)
            let deadline = try XCTUnwrap(session.deadline)
            XCTAssertFalse(model.playDraft(draft, session: stale, confirmed: true, at: deadline))
            XCTAssertNil(model.flaggedColor)
            XCTAssertTrue(model.clockRunning(.white))
            XCTAssertFalse(model.playDraft(draft, session: session, confirmed: false, at: deadline))
            XCTAssertNil(model.result)
            XCTAssertEqual(model.record.moves.count, 2)

            settings.timeControl = nil
            let accepted = model.playDraft(
                draft, session: session, confirmed: true,
                at: deadline.addingTimeInterval(offset))
            XCTAssertEqual(accepted, offset < 0)
            if offset < 0 {
                XCTAssertNil(model.result)
                XCTAssertTrue(model.record.moves.isEmpty)
            } else {
                XCTAssertEqual(model.flaggedColor, .white)
                XCTAssertEqual(model.result?.kind, "timeForfeit")
                XCTAssertEqual(model.result?.winner, .black)
                XCTAssertEqual(model.record.moves.count, 2)
                XCTAssertEqual(model.timeLeft(.white), 0)
                XCTAssertFalse(model.clockRunning(.white))
            }
            XCTAssertFalse(model.playDraft(draft, session: session, confirmed: true, at: deadline))
        }
    }

    @MainActor
    func testCompetitiveAndPendingActionsBlockEditing() async throws {
        XCTAssertNil(GameModel(competitive: true, record: GameRecord()).editorSession)
        let settings = AppSettings.shared
        let confirm = settings.confirmMove, queen = settings.autoQueen
        defer { settings.confirmMove = confirm; settings.autoQueen = queen }
        settings.confirmMove = true
        settings.autoQueen = false
        let model = GameModel(competitive: false, record: GameRecord())
        let session = try XCTUnwrap(model.editorSession)
        model.tap(12)
        model.tap(28)
        XCTAssertNotNil(model.pendingMove)
        XCTAssertNil(model.editorSession)
        XCTAssertFalse(model.playDraft(PositionDraft(.start), session: session, confirmed: true))
        XCTAssertNotNil(model.pendingMove)
        let start = try XCTUnwrap(Position(fen: "4k3/P7/8/8/8/8/8/4K3 w - - 0 1"))
        let promotion = GameModel(competitive: false, record: GameRecord(start: start))
        promotion.tap(48)
        promotion.tap(56)
        XCTAssertNotNil(promotion.promotionChoices)
        XCTAssertNil(promotion.editorSession)
    }
}
#endif
