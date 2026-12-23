#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class PromotionPickerTests: XCTestCase {
    func testAllFilesAndOrientationsKeepQueenAtDestinationAndRowsInsideBoard() throws {
        for rank in [0, 7] {
            for file in 0..<8 {
                for whiteBelow in [false, true] {
                    let square = try XCTUnwrap(
                        BoardCoordinates.displayPosition(for: rank * 8 + file, whiteAtBottom: whiteBelow))
                    let layout = PromotionLayout(square: square, size: 320)
                    let queen = try XCTUnwrap(layout.rows.firstIndex(of: .piece(.queen)))
                    XCTAssertEqual(layout.center.x, CGFloat(whiteBelow ? file : 7 - file) * 40 + 20)
                    XCTAssertEqual(layout.center.y + CGFloat(queen - 2) * 40, (rank == 7) == whiteBelow ? 20 : 300)
                    XCTAssertEqual(Set(layout.rows.compactMap { $0.kind }), [.queen, .rook, .bishop, .knight])
                    XCTAssertEqual(layout.rows.count, 5)
                    XCTAssertTrue((100...220).contains(layout.center.y))
                }
            }
        }
    }

    func testZoomedProjectionClampsToVisibleBoard() {
        let square = BoardGridCoordinate(row: 0, column: 0)
        for point in [CGPoint(x: -70, y: -120), CGPoint(x: 500, y: 440), CGPoint(x: 160, y: 160)] {
            let layout = PromotionLayout(square: square, size: 320, projected: point)
            XCTAssertTrue((20...300).contains(layout.center.x))
            XCTAssertTrue((100...220).contains(layout.center.y))
        }
    }

    func testCameraMotionAndResizeReverseNavigationWithoutChangingActions() {
        let square = BoardGridCoordinate(row: 0, column: 0)
        let top = PromotionLayout(square: square, size: 320, projected: CGPoint(x: 80, y: 40))
        let bottom = PromotionLayout(square: square, size: 480, projected: CGPoint(x: 370, y: 440))
        XCTAssertEqual(top.center, CGPoint(x: 80, y: 120))
        XCTAssertEqual(bottom.center, CGPoint(x: 370, y: 320))
        XCTAssertEqual(bottom.rows, Array(top.rows.reversed()))
        for action in top.rows {
            XCTAssertEqual(top.stepping(from: action, by: 1), bottom.stepping(from: action, by: -1))
        }
        XCTAssertEqual(top.stepping(from: .piece(.queen), by: -1), .cancel)
        XCTAssertEqual(bottom.stepping(from: .cancel, by: -1), .piece(.queen))
    }

    @MainActor
    func testTapAndCaptureDragWithConfirmationCancellationAndStaleChoice() async throws {
        let settings = AppSettings.shared
        let saved = (settings.autoQueen, settings.confirmMove, settings.soundsEnabled, settings.learnOpeningMoves)
        defer { (settings.autoQueen, settings.confirmMove, settings.soundsEnabled, settings.learnOpeningMoves) = saved }
        settings.confirmMove = true
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false
        for (fen, from, to) in [
            ("4k3/P7/8/8/8/8/8/4K3 w - - 0 1", "a7", "a8"),
            ("4k3/8/8/8/8/8/6p1/4K2R b - - 0 1", "g2", "h1"),
        ] {
            let start = try XCTUnwrap(Position(fen: fen))
            let source = Sq.parse(from)!
            let target = Sq.parse(to)!
            for kind in GameModel.Promotion.kinds {
                settings.autoQueen = false
                let game = GameModel(
                    competitive: true, record: GameRecord(start: start),
                    human: start.sideToMove
                ) { _ in }
                game.tap(source)
                game.tap(target)
                let old = try XCTUnwrap(game.promotionChoices)
                XCTAssertEqual(old.color, start.sideToMove)
                XCTAssertFalse(game.beginDrag(source))
                game.cancelPremove()
                XCTAssertNil(game.selected)
                XCTAssertTrue(game.beginDrag(source))
                game.drop(from: source, to: target)
                let current = try XCTUnwrap(game.promotionChoices)
                game.choosePromotion(.queen, for: old)
                XCTAssertNil(game.pendingMove)
                game.choosePromotion(kind, for: current)
                XCTAssertNil(game.promotionChoices)
                XCTAssertEqual(game.pendingMove?.promotion, kind)
                XCTAssertTrue(game.record.moves.isEmpty)
                game.cancelPendingMove()
                settings.autoQueen = true
                game.tap(source)
                game.tap(target)
                XCTAssertNil(game.promotionChoices)
                XCTAssertEqual(game.pendingMove?.promotion, .queen)
                game.confirmPendingMove()
                XCTAssertEqual(game.position.board[target], Piece(.queen, start.sideToMove))
            }
        }
    }
}
#endif
