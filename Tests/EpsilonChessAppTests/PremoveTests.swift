#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class PremoveTests: XCTestCase {
    @MainActor
    private func withGame(
        _ fen: String, competitive: Bool = true, _ test: (GameModel, () -> [GameModel.ReplyHandler]) throws -> Void
    ) throws {
        let start = try XCTUnwrap(Position(fen: fen))
        let settings = AppSettings.shared
        let originalEngine = settings.engineChoice
        defer { settings.engineChoice = originalEngine }
        settings.engineChoice = .epsilon
        let saved = (
            settings.enablePremoves, settings.confirmMove, settings.learnOpeningMoves,
            settings.soundsEnabled, settings.timeControlCode, settings.allowTakebacks, settings.autoQueen
        )
        defer {
            (
                settings.enablePremoves, settings.confirmMove, settings.learnOpeningMoves,
                settings.soundsEnabled, settings.timeControlCode, settings.allowTakebacks, settings.autoQueen
            ) = saved
        }
        settings.autoQueen = false
        settings.enablePremoves = true
        settings.confirmMove = false
        settings.learnOpeningMoves = false
        settings.soundsEnabled = false
        settings.timeControl = nil
        settings.allowTakebacks = true
        var replies: [GameModel.ReplyHandler] = []
        let model = GameModel(
            competitive: competitive, record: GameRecord(start: start),
            human: start.sideToMove == .white ? .black : .white
        ) {
            replies.append($0)
        }
        try test(model, { replies })
    }

    @MainActor
    private func decision(_ uci: String, in model: GameModel) throws -> Decision {
        let move = try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci })
        return Decision(
            move: move, san: model.position.san(move), source: .quiet,
            summary: "", notes: [], line: "", evaluation: nil)
    }

    @MainActor
    func testFivePremovesRevalidateOneAtATimeAndChargeTheClock() async throws {
        try withGame(Position.startFEN) { model, replies in
            AppSettings.shared.timeControl = TimeControl(minutes: 5, increment: 0)
            model.newGame(as: .black)
            for pair in [("e7", "e5"), ("e5", "e4"), ("g8", "f6"), ("b8", "c6"), ("a7", "a6"), ("b7", "b6")] {
                model.tap(Sq.parse(pair.0)!)
                model.tap(Sq.parse(pair.1)!)
            }
            XCTAssertEqual(model.premoves.map(\.uci), ["e7e5", "e5e4", "g8f6", "b8c6", "a7a6"])
            XCTAssertTrue(model.record.moves.isEmpty)
            let first = try XCTUnwrap(replies().last)
            first(try decision("a2a3", in: model))
            XCTAssertEqual(model.premoves.count, 4)
            XCTAssertEqual(try XCTUnwrap(model.timeLeft(.black)), 299.9, accuracy: 0.001)
            let second = try XCTUnwrap(replies().last)
            second(try decision("e2e4", in: model))
            XCTAssertTrue(model.premoves.isEmpty)
            XCTAssertTrue(model.isHumanTurn)
            XCTAssertEqual(model.record.moves.map(\.uci), ["a2a3", "e7e5", "e2e4"])
        }
    }

    @MainActor
    func testPremoveChainAndTapCancellation() async throws {
        try withGame(Position.startFEN) { model, replies in
            for square in ["e7", "e5", "e5", "e4"] { model.tap(Sq.parse(square)!) }
            XCTAssertEqual(model.premoves.count, 2)
            model.tap(Sq.parse("e7")!)
            XCTAssertTrue(model.premoves.isEmpty)
            for square in ["e7", "e5", "e5", "e4"] { model.tap(Sq.parse(square)!) }
            for reply in ["a2a3", "a3a4"] {
                let finish = try XCTUnwrap(replies().last)
                finish(try decision(reply, in: model))
            }
            XCTAssertEqual(model.record.moves.map(\.uci), ["a2a3", "e7e5", "a3a4", "e5e4"])
            XCTAssertTrue(model.premoves.isEmpty)
        }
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
            XCTAssertFalse(model.canUndo)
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
            ("4k3/8/8/8/8/8/1p6/4K3 w - - 0 1", "e1f1", "b2", "b1", "b2b1q"),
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
    func testFlipPreservesEveryActionIncludingCancelAcrossPremoveReply() async throws {
        for flipped in [false, true] {
            for beforeReply in [false, true] {
                try withGame("4k3/8/8/8/8/8/1p6/4K3 w - - 0 1", competitive: false) { model, replies in
                    model.flipped = flipped
                    let finish = try XCTUnwrap(replies().first)
                    if !beforeReply { finish(try decision("e1f1", in: model)) }
                    let to = Sq.parse("b1")!
                    let square = try XCTUnwrap(
                        BoardCoordinates.displayPosition(for: to, whiteAtBottom: model.whiteAtBottom))
                    let initial = PromotionLayout(square: square, size: 320)
                    for action in initial.rows {
                        model.tap(Sq.parse("b2")!)
                        model.tap(to)
                        let choice = try XCTUnwrap(model.promotionChoices)
                        XCTAssertEqual(choice.isPremove, beforeReply)
                        model.flipped.toggle()
                        let reversed = try XCTUnwrap(
                            BoardCoordinates.displayPosition(for: to, whiteAtBottom: model.whiteAtBottom))
                        let layout = PromotionLayout(square: reversed, size: 320)
                        XCTAssertEqual(layout.rows, Array(initial.rows.reversed()))
                        XCTAssertFalse(model.canOfferDraw)
                        XCTAssertNil(model.beginDrawOffer())
                        AppSettings.shared.confirmMove = true
                        action.activate(on: model, for: choice)
                        XCTAssertNil(model.promotionChoices)
                        XCTAssertEqual((beforeReply ? model.premove : model.pendingMove)?.promotion, action.kind)
                        XCTAssertEqual(model.record.moves.count, beforeReply ? 0 : 1)
                        model.cancelPremove()
                        model.cancelPendingMove()
                        model.flipped.toggle()
                    }
                    if beforeReply { finish(try decision("e1f1", in: model)) }
                    XCTAssertTrue(model.canOfferDraw)
                }
            }
        }
    }

    @MainActor
    func testDelayedOfferCannotAdjudicatePromotionOrClearNewOffer() async throws {
        try withGame("4k3/8/8/8/8/8/1p6/4K3 w - - 0 1", competitive: false) { model, replies in
            let white = try XCTUnwrap(replies().first)
            white(try decision("e1f1", in: model))
            let old = try XCTUnwrap(model.beginDrawOffer())
            XCTAssertTrue(model.isConsideringDraw)
            model.tap(Sq.parse("b2")!)
            model.tap(Sq.parse("b1")!)
            let choice = try XCTUnwrap(model.promotionChoices)
            model.choosePromotion(.rook, for: choice)
            XCTAssertFalse(model.isConsideringDraw)
            XCTAssertEqual(model.record.moves.last?.uci, "b2b1r")
            let reply = try XCTUnwrap(replies().last)
            reply(try decision("f1g2", in: model))
            let current = try XCTUnwrap(model.beginDrawOffer())
            old(true)
            old(false)
            XCTAssertTrue(model.isConsideringDraw)
            XCTAssertNil(model.drawOfferReply)
            XCTAssertNil(model.result)
            current(false)
            XCTAssertFalse(model.isConsideringDraw)
            XCTAssertNotNil(model.drawOfferReply)
            XCTAssertFalse(model.canOfferDraw)
            current(true)
            XCTAssertNil(model.result)
        }
    }

    @MainActor
    func testDrawAcceptanceBetweenClockTicks() async throws {
        for offset in [-0.001, 0.0, 0.001] {
            try withGame(Position.startFEN, competitive: false) { model, replies in
                model.preferredTimeControl = TimeControl(minutes: 1, increment: 5)
                model.newGame(as: .white)
                model.play(try decision("e2e4", in: model).move)
                let reply = try XCTUnwrap(replies().last)
                reply(try decision("e7e5", in: model))
                XCTAssertTrue(model.clockRunning(.white))
                // No suspension on the main actor. Only the callback clock advances.
                let displayed = try XCTUnwrap(model.timeLeft(.white))
                XCTAssertGreaterThan(displayed, 0)
                let deadline = model.now.addingTimeInterval(displayed)
                let finish = try XCTUnwrap(model.beginDrawOffer(clock: { deadline.addingTimeInterval(offset) }))
                finish(true)
                XCTAssertEqual(model.result?.kind, offset < 0 ? "drawAgreed" : "timeForfeit")
                XCTAssertEqual(model.flaggedColor, offset < 0 ? nil : PieceColor.white)
                XCTAssertEqual(model.result?.winner, offset < 0 ? nil : PieceColor.black)
                XCTAssertEqual(try XCTUnwrap(model.timeLeft(.white)), max(0, -offset), accuracy: 0.000001)
                XCTAssertFalse(model.clockRunning(.white))
                XCTAssertFalse(model.isConsideringDraw)
                let terminal = model.result
                finish(false)
                finish(true)
                XCTAssertEqual(model.result, terminal)
                XCTAssertNil(model.drawOfferReply)
            }
        }
    }

    @MainActor
    func testStaleDrawAcceptanceCannotFlagReplacementGame() async throws {
        try withGame(Position.startFEN, competitive: false) { model, replies in
            model.preferredTimeControl = TimeControl(minutes: 1)
            model.newGame(as: .white)
            model.play(try decision("e2e4", in: model).move)
            let first = try XCTUnwrap(replies().last)
            first(try decision("e7e5", in: model))
            let stale = try XCTUnwrap(
                model.beginDrawOffer(clock: {
                    XCTFail("Stale reply consulted the replacement clock")
                    return Date.distantFuture
                }))
            model.newGame(as: .white)
            model.play(try decision("e2e4", in: model).move)
            let second = try XCTUnwrap(replies().last)
            second(try decision("e7e5", in: model))
            let current = try XCTUnwrap(model.beginDrawOffer())
            let balance = model.timeLeft(.white)
            stale(true)
            XCTAssertTrue(model.isConsideringDraw)
            XCTAssertTrue(model.clockRunning(.white))
            XCTAssertEqual(model.timeLeft(.white), balance)
            XCTAssertNil(model.result)
            current(true)
            XCTAssertEqual(model.result?.kind, "drawAgreed")
        }
    }

    @MainActor
    func testAcceptedOfferDismissesUncommittedPromotionAndResignationInvalidatesReply() async throws {
        for resign in [false, true] {
            try withGame("4k3/8/8/8/8/8/1p6/4K3 w - - 0 1", competitive: false) { model, replies in
                let white = try XCTUnwrap(replies().first)
                white(try decision("e1f1", in: model))
                let finish = try XCTUnwrap(model.beginDrawOffer())
                model.tap(Sq.parse("b2")!)
                model.tap(Sq.parse("b1")!)
                let choice = try XCTUnwrap(model.promotionChoices)
                if resign { model.resign() }
                finish(true)
                XCTAssertFalse(model.isConsideringDraw)
                XCTAssertNil(model.promotionChoices)
                XCTAssertNil(model.timeLeft(.black))
                XCTAssertEqual(model.result?.kind, resign ? "resignationWithInsufficientMaterial" : "drawAgreed")
                XCTAssertNil(model.result?.winner)  // White has only a king.
                model.choosePromotion(.queen, for: choice)
                XCTAssertEqual(model.record.moves.count, 1)
            }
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
