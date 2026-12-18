#if os(macOS)
import AppKit
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class BoardInteractionTests: XCTestCase {
    func testSecondaryHitsFollowOrientationAndRejectOutsidePoints() {
        let size = CGSize(width: 336, height: 336)
        for whiteBelow in [true, false] {
            for row in 0..<8 {
                for column in 0..<8 {
                    let center = CGPoint(x: 42 * column + 21, y: 42 * row + 21)
                    let expected = whiteBelow ? (7 - row) * 8 + column : row * 8 + 7 - column
                    XCTAssertEqual(BoardAnnotationGesture.square(at: center, size: size, whiteAtBottom: whiteBelow), expected)
                }
            }
            for point in [CGPoint(x: -1, y: 0), CGPoint(x: 336, y: 0), CGPoint(x: 0, y: 336)] {
                XCTAssertNil(BoardAnnotationGesture.square(at: point, size: size, whiteAtBottom: whiteBelow))
            }
        }
        XCTAssertNil(BoardAnnotationGesture.square(at: .zero, size: .zero, whiteAtBottom: true))
    }

    @MainActor
    private func withBoard(_ test: () throws -> Void) rethrows {
        let settings = AppSettings.shared
        let saved = (settings.enablePremoves, settings.confirmMove, settings.autoQueen, settings.soundsEnabled,
                     settings.learnOpeningMoves, settings.timeControlCode, settings.allowTakebacks)
        let defaults = UserDefaults.standard
        let keys = ["boardAnnotations.v1", "enablePremoves", "confirmMove", "autoQueen", "soundsEnabled",
                    "learnOpeningMoves", "timeControl", "allowTakebacks"]
        let raw = keys.map { defaults.object(forKey: $0) }
        defer {
            (settings.enablePremoves, settings.confirmMove, settings.autoQueen, settings.soundsEnabled,
             settings.learnOpeningMoves, settings.timeControlCode, settings.allowTakebacks) = saved
            for (key, value) in zip(keys, raw) { defaults.set(value, forKey: key) }
        }
        settings.enablePremoves = true
        settings.confirmMove = false
        settings.autoQueen = false
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false
        settings.timeControl = nil
        settings.allowTakebacks = true
        try test()
    }

    @MainActor
    func testSecondaryTogglePreviewAndCancellationPreservePremove() async throws {
        withBoard {
            let model = GameModel(competitive: true, record: GameRecord(), human: .black) { _ in }
            let from = Sq.parse("e7")!, to = Sq.parse("e5")!
            model.tap(from)
            model.tap(to)
            let input = BoardMouseInput()
            var preview: BoardAnnotationArrow?
            input.target = BoardAnnotationTarget(model: model) { preview = $0 }
            XCTAssertFalse(input.handle(.leftMouseDown, at: from))
            XCTAssertFalse(input.handle(.rightMouseDown, at: nil))
            XCTAssertFalse(input.handle(.rightMouseUp, at: from))
            for marked in [true, false] {
                XCTAssertTrue(input.handle(.rightMouseDown, at: to))
                XCTAssertTrue(input.handle(.rightMouseUp, at: to))
                XCTAssertEqual(model.annotationSquares.contains(to), marked)
            }

            let arrow = BoardAnnotationArrow(from: from, to: to)
            XCTAssertTrue(input.handle(.rightMouseDown, at: from))
            XCTAssertTrue(input.handle(.rightMouseDragged, at: to))
            XCTAssertEqual(preview, arrow)
            XCTAssertTrue(model.annotationArrows.isEmpty)
            input.cancel()
            XCTAssertNil(preview)
            XCTAssertFalse(input.handle(.rightMouseUp, at: to))
            for end in [nil, from] {
                XCTAssertTrue(input.handle(.rightMouseDown, at: from))
                XCTAssertTrue(input.handle(.rightMouseDragged, at: to))
                XCTAssertTrue(input.handle(.rightMouseUp, at: end))
                XCTAssertNil(preview)
                XCTAssertTrue(model.annotationSquares.isEmpty)
                XCTAssertTrue(model.annotationArrows.isEmpty)
            }
            for marked in [true, false] {
                XCTAssertTrue(input.handle(.rightMouseDown, at: from))
                XCTAssertTrue(input.handle(.rightMouseDragged, at: to))
                XCTAssertTrue(input.handle(.rightMouseUp, at: to))
                XCTAssertEqual(model.annotationArrows, marked ? [arrow] : [])
            }
            XCTAssertTrue(input.handle(.rightMouseDown, at: from))
            model.flipped.toggle()
            XCTAssertFalse(input.handle(.rightMouseUp, at: to))
            XCTAssertTrue(model.annotationArrows.isEmpty)
            XCTAssertEqual(model.premove?.uci, "e7e5")
            XCTAssertTrue(model.record.moves.isEmpty)
        }
    }

    @MainActor
    func testPickerBlocksSecondaryInputAndFlightUntilPromotionCommits() async throws {
        try withBoard {
            for (fen, from, to) in [("4k3/P7/8/8/8/8/8/4K3 w - - 0 1", "a7", "a8"),
                                    ("4k3/8/8/8/8/8/6p1/4K2R b - - 0 1", "g2", "h1")] {
                let start = try XCTUnwrap(Position(fen: fen))
                let model = GameModel(competitive: true, record: GameRecord(start: start), human: start.sideToMove) { _ in }
                let origin = Sq.parse(from)!, destination = Sq.parse(to)!
                let target = BoardAnnotationTarget(model: model) { _ in }
                model.tap(origin)
                model.tap(destination)
                let choice = try XCTUnwrap(model.promotionChoices)
                XCTAssertFalse(target.isCurrent)
                BoardAnnotationGesture(from: origin).finish(at: destination, on: model)
                BoardAnnotationGesture(from: destination).finish(at: destination, on: model)
                XCTAssertTrue(model.annotationArrows.isEmpty)
                XCTAssertTrue(model.annotationSquares.isEmpty)
                XCTAssertNil(model.boardMotion)
                PromotionAction.cancel.activate(on: model, for: choice)
                XCTAssertNil(model.boardMotion)
                XCTAssertTrue(model.record.moves.isEmpty)
                model.flipped.toggle()
                model.tap(origin)
                model.tap(destination)
                let current = try XCTUnwrap(model.promotionChoices)
                PromotionAction.piece(.queen).activate(on: model, for: choice)
                XCTAssertNil(model.boardMotion)
                PromotionAction.piece(.knight).activate(on: model, for: current)
                XCTAssertNil(model.promotionChoices)
                XCTAssertEqual(model.boardMotion?.legs, [.init(from: origin, to: destination, piece: Piece(.pawn, start.sideToMove))])
                XCTAssertEqual(model.position.board[destination], Piece(.knight, start.sideToMove))
            }
        }
    }

    @MainActor
    func testPromotionPremoveAnimatesOnlyWhenTheReplyMakesItLegal() async throws {
        try withBoard {
            let start = try XCTUnwrap(Position(fen: "4k3/8/8/8/8/8/1p6/4K3 w - - 0 1"))
            var reply: GameModel.ReplyHandler?
            let model = GameModel(competitive: true, record: GameRecord(start: start), human: .black) { reply = $0 }
            let from = Sq.parse("b2")!, to = Sq.parse("b1")!
            XCTAssertTrue(model.beginDrag(from))
            model.drop(from: from, to: to)
            let choice = try XCTUnwrap(model.promotionChoices)
            XCTAssertTrue(choice.isPremove)
            PromotionAction.piece(.rook).activate(on: model, for: choice)
            XCTAssertEqual(model.premove?.uci, "b2b1r")
            XCTAssertNil(model.boardMotion)
            let finish = try XCTUnwrap(reply)
            let move = try XCTUnwrap(start.legalMoves().first { $0.uci == "e1f1" })
            finish(Decision(move: move, san: start.san(move), source: .quiet, summary: "", notes: [], line: "", evaluation: nil))
            XCTAssertEqual(model.record.moves.map(\.uci), ["e1f1", "b2b1r"])
            XCTAssertEqual(model.boardMotion?.legs, [.init(from: from, to: to, piece: Piece(.pawn, .black))])
            XCTAssertEqual(model.position.board[to], Piece(.rook, .black))
        }
    }

    @MainActor
    func testMotionForCastlingCaptureAndEnPassant() async throws {
        try withBoard {
            let castles = "r3k2r/8/8/8/8/8/8/R3K2R"
            for (fen, uci, paths) in [
                (castles + " w KQkq - 0 1", "e1g1", ["e1g1", "h1f1"]),
                (castles + " b KQkq - 0 1", "e8c8", ["e8c8", "a8d8"]),
                (castles + " w KQkq - 0 1", "a1a8", ["a1a8"]),
                ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2", "e5d6", ["e5d6"])
            ] {
                let start = try XCTUnwrap(Position(fen: fen))
                let model = GameModel(competitive: true, record: GameRecord(start: start), human: start.sideToMove) { _ in }
                model.play(try XCTUnwrap(start.legalMoves().first { $0.uci == uci }))
                let motion = try XCTUnwrap(model.boardMotion)
                XCTAssertEqual(motion.legs.map { Sq.name($0.from) + Sq.name($0.to) }, paths)
                for leg in motion.legs {
                    XCTAssertNil(model.position.board[leg.from])
                    XCTAssertEqual(model.position.board[leg.to], leg.piece)
                }
                if uci == "e5d6" { XCTAssertNil(model.position.board[Sq.parse("d5")!]) }
                XCTAssertNil(motion.playback(reduceMotion: true, alreadyShown: nil))
                XCTAssertNil(motion.playback(reduceMotion: false, alreadyShown: motion.id))
                XCTAssertEqual(motion.playback(reduceMotion: false, alreadyShown: nil)?.id, motion.id)
                XCTAssertEqual(model.record.moves.map(\.uci), [uci])
            }
        }
    }

    @MainActor
    func testFlipResetReviewAndUndoInvalidateInputAndMotion() async throws {
        try withBoard {
            let model = GameModel(competitive: true, record: GameRecord(), human: .white) { _ in }
            @MainActor func target() -> BoardAnnotationTarget { BoardAnnotationTarget(model: model) { _ in } }
            let initial = target()
            model.flipped.toggle()
            XCTAssertFalse(initial.isCurrent)
            let flipped = target()
            model.newLocalGame()
            XCTAssertFalse(flipped.isCurrent)
            let live = target()
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e2e4" }))
            XCTAssertFalse(live.isCurrent)
            XCTAssertNotNil(model.boardMotion)
            let after = target()
            model.reviewMove(0)
            XCTAssertFalse(after.isCurrent)
            XCTAssertNil(model.boardMotion)
            model.reviewMove(nil)
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e7e5" }))
            XCTAssertNotNil(model.boardMotion)
            model.undo()
            XCTAssertNil(model.boardMotion)
            XCTAssertEqual(model.record.moves.count, 1)
        }
    }
}
#endif
