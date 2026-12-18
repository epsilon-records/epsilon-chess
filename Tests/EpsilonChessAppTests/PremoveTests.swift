#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class PremoveTests: XCTestCase {
    @MainActor
    private func withGame(_ fen: String, _ test: (GameModel, () -> [GameModel.ReplyHandler]) throws -> Void) throws {
        let start = try XCTUnwrap(Position(fen: fen))
        let settings = AppSettings.shared
        let saved = (settings.enablePremoves, settings.confirmMove, settings.learnOpeningMoves,
                     settings.soundsEnabled, settings.timeControlCode, settings.allowTakebacks, settings.autoQueen)
        defer {
            (settings.enablePremoves, settings.confirmMove, settings.learnOpeningMoves,
             settings.soundsEnabled, settings.timeControlCode, settings.allowTakebacks, settings.autoQueen) = saved
        }
        settings.autoQueen = false
        settings.enablePremoves = true
        settings.confirmMove = false
        settings.learnOpeningMoves = false
        settings.soundsEnabled = false
        settings.timeControl = nil
        settings.allowTakebacks = true
        var replies: [GameModel.ReplyHandler] = []
        let model = GameModel(competitive: true, record: GameRecord(start: start),
                              human: start.sideToMove == .white ? .black : .white) {
            replies.append($0)
        }
        try test(model, { replies })
    }

    @MainActor
    private func decision(_ uci: String, in model: GameModel) throws -> Decision {
        let move = try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci })
        return Decision(move: move, san: model.position.san(move), source: .quiet,
                        summary: "", notes: [], line: "", evaluation: nil)
    }

    @MainActor
    func testBlackDragIgnoresOldSearchEvenAfterResetToIdenticalBoard() async throws {
        try withGame(Position.startFEN) { model, replies in
            let old = try XCTUnwrap(replies().first)
            let white = try decision("e2e4", in: model)
            XCTAssertFalse(model.beginDrag(Sq.parse("e2")!))
            model.tap(Sq.parse("e2")!)
            XCTAssertNil(model.selected)
            model.tap(Sq.parse("e7")!)
            model.tap(Sq.parse("e5")!)
            XCTAssertEqual(model.premove?.uci, "e7e5")
            model.newGame(as: .black)
            XCTAssertNil(model.premove)
            XCTAssertEqual(replies().count, 2)
            let current = try XCTUnwrap(replies().last)
            XCTAssertTrue(model.beginDrag(Sq.parse("c7")!))
            model.drop(from: Sq.parse("c7")!, to: Sq.parse("c5")!)
            old(white)
            XCTAssertTrue(model.record.moves.isEmpty)
            XCTAssertEqual(model.premove?.uci, "c7c5")
            current(white)
            XCTAssertNil(model.premove)
            model.tap(Sq.parse("g8")!)
            model.tap(Sq.parse("f6")!)
            current(white)
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4", "c7c5"])
            XCTAssertEqual(model.premove?.uci, "g8f6")
            XCTAssertEqual(replies().count, 3)
            XCTAssertTrue(model.qualities.isEmpty)
            model.resign()
            XCTAssertNil(model.premove)
            model.undo()
            XCTAssertNil(model.result)
            XCTAssertTrue(model.isThinking)
            XCTAssertNil(model.premove)
        }
    }

    @MainActor
    func testTapRevalidatesAfterReply() async throws {
        let cases: [(String, String, String, String, String?)] = [
            ("4k3/3p4/8/4P3/8/8/8/4K3 b - - 0 1", "d7d5", "e5", "d6", "e5d6"),
            ("4k3/3p4/8/4P3/8/8/8/4K3 b - - 0 1", "d7d6", "e5", "d6", "e5d6"),
            ("4k3/3p4/8/4P3/8/8/8/4K3 b - - 0 1", "e8f8", "e5", "d6", nil),
            ("4k3/8/8/8/8/r7/P7/4K3 b - - 0 1", "a3a2", "a2", "a3", nil),
            ("r5k1/8/8/8/8/8/P7/4K3 b - - 0 1", "a8e8", "a2", "a3", nil),
            ("r5k1/8/8/8/8/8/8/4K2R b K - 0 1", "a8f8", "e1", "g1", nil),
            ("r5k1/8/8/8/8/8/8/4K2R b K - 0 1", "a8a7", "e1", "g1", "e1g1"),
            ("4k3/8/8/8/8/8/1p6/4K3 w - - 0 1", "e1f1", "b2", "b1", "b2b1q")
        ]
        for (fen, reply, from, to, expected) in cases {
            try withGame(fen) { model, replies in
                AppSettings.shared.autoQueen = true
                model.tap(Sq.parse(from)!)
                model.tap(Sq.parse(to)!)
                XCTAssertEqual(model.premove?.uci, from + to)
                let finish = try XCTUnwrap(replies().first)
                finish(try decision(reply, in: model))
                XCTAssertNil(model.premove, reply)
                XCTAssertEqual(model.record.moves.map(\.uci), [reply] + [expected].compactMap { $0 }, reply)
                if reply == "d7d5" { XCTAssertNil(model.position.board[Sq.parse("d5")!]) }
            }
        }
    }

    @MainActor
    func testPromotionBeforeAndAfterReply() async throws {
        for chooseEarly in [true, false] {
            try withGame("4k3/8/8/8/8/8/1p6/4K3 w - - 0 1") { model, replies in
                let from = Sq.parse("b2")!
                XCTAssertTrue(model.beginDrag(from))
                model.drop(from: from, to: Sq.parse("b1"))
                let choice = try XCTUnwrap(model.promotionChoices)
                XCTAssertEqual(choice.color, .black)
                XCTAssertNil(model.premove)
                if chooseEarly {
                    model.choosePromotion(.knight, for: choice)
                    XCTAssertEqual(model.premove?.uci, "b2b1n")
                }
                let finish = try XCTUnwrap(replies().first)
                finish(try decision("e1f1", in: model))
                if !chooseEarly {
                    XCTAssertEqual(model.record.moves.count, 1)
                    model.choosePromotion(.knight, for: choice)
                }
                XCTAssertNil(model.promotionChoices)
                XCTAssertNil(model.premove)
                XCTAssertEqual(model.record.moves.map(\.uci), ["e1f1", "b2b1n"])
            }
        }
    }

    @MainActor
    func testReplyCanInvalidateOpenPicker() async throws {
        try withGame("4k3/8/8/8/8/8/1p6/1R2K3 w - - 0 1") { model, replies in
            model.tap(Sq.parse("b2")!)
            model.tap(Sq.parse("b1")!)
            let choice = try XCTUnwrap(model.promotionChoices)
            let finish = try XCTUnwrap(replies().first)
            finish(try decision("b1b2", in: model))
            XCTAssertNil(model.promotionChoices)
            model.choosePromotion(.queen, for: choice)
            XCTAssertEqual(model.record.moves.map(\.uci), ["b1b2"])
        }
    }

    @MainActor
    func testCancellationAndFailedReply() async throws {
        try withGame(Position.startFEN) { model, replies in
            model.tap(Sq.parse("e7")!)
            model.tap(Sq.parse("e5")!)
            model.cancelPremove()
            let finish = try XCTUnwrap(replies().first)
            finish(try decision("e2e4", in: model))
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4"])
            XCTAssertNil(model.premove)
        }
        try withGame(Position.startFEN) { model, replies in
            model.tap(Sq.parse("e7")!)
            model.tap(Sq.parse("e5")!)
            let finish = try XCTUnwrap(replies().first)
            finish(nil)
            XCTAssertNil(model.premove)
            finish(try decision("e2e4", in: model))
            XCTAssertTrue(model.record.moves.isEmpty)
        }
    }
}
#endif
