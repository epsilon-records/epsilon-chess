#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class BoardEditorTests: XCTestCase {
    func testNativeRoundTrips() throws {
        for fen in [Position.startFEN, "r3k2r/8/8/8/8/8/8/R3K2R b Kq - 17 42",
                    "4k3/8/8/3Pp3/8/8/8/4K3 w - e6 0 2", "4k3/8/8/8/4P3/8/8/4K3 b - e3 0 1"] {
            let position = try XCTUnwrap(Position(fen: fen))
            let draft = PositionDraft(position)
            XCTAssertEqual(draft.fen, fen)
            let validated = try draft.validate().get()
            XCTAssertEqual(validated.fen, fen)
            XCTAssertEqual(validated.legalMoves(), position.legalMoves())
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
