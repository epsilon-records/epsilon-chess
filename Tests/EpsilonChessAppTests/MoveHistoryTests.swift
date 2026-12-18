#if os(macOS)
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class MoveHistoryTests: XCTestCase {
    @MainActor
    func testJumpStepAndBranchLeaveMainLineIntact() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 *").game
        let model = GameModel(competitive: false, record: game)
        func step(_ key: KeyEquivalent) -> Bool {
            MoveList.step(key, modifiers: [], voiceOver: false, model: model)
        }

        XCTAssertFalse(step(.rightArrow))
        model.reviewMove(2) // Same one-based ply as the e5 button.
        XCTAssertEqual(model.lastMove?.uci, "e7e5")
        XCTAssertTrue(step(.leftArrow))
        XCTAssertEqual(model.reviewPly, 1)
        model.beginOpeningExplorer()
        XCTAssertEqual(model.explorerVariationPrefixMoves, ["e2e4"])
        model.exploreOpeningMove(try XCTUnwrap(model.explorerLegalMoves.first { $0.uci == "c7c5" }))
        XCTAssertEqual(model.explorerContinuationUCI, ["c7c5"])
        model.undoOpeningExplorerMove()
        model.undoOpeningExplorerMove()
        XCTAssertEqual(model.explorerMoves, ["e4"])
        XCTAssertTrue(model.loadExplorerVariation(startFEN: game.start.fen, prefixMoves: ["e2e4"],
                                                 continuationMoves: ["c7c5"]))
        XCTAssertEqual(model.explorerMoves, ["e4", "c5"])
        XCTAssertEqual(model.reviewPly, 1)
        XCTAssertTrue(step(.leftArrow))
        XCTAssertFalse(step(.leftArrow))
        XCTAssertEqual(model.position.fen, game.start.fen)
        for _ in 1...3 { XCTAssertTrue(step(.rightArrow)) }
        XCTAssertFalse(model.isReviewing)
        XCTAssertEqual(model.position.fen, game.current.fen)
        XCTAssertEqual(model.analysisMainlineMoves, ["e2e4", "e7e5", "g1f3"])
    }

    @MainActor
    func testHistoryYieldsToOtherInputAndLiveCompetition() async throws {
        var game = try PGNImporter.importGame("1. e4 e5 *").game
        let model = GameModel(competitive: false, record: game)
        for modifiers: EventModifiers in [.command, [.command, .option], .option, .shift, .control] {
            XCTAssertFalse(MoveList.step(.leftArrow, modifiers: modifiers, voiceOver: false, model: model))
        }
        XCTAssertFalse(MoveList.step(.leftArrow, modifiers: [], voiceOver: true, model: model))
        XCTAssertFalse(model.isReviewing)
        XCTAssertTrue(MoveList.step(.leftArrow, modifiers: .numericPad, voiceOver: false, model: model))

        let live = GameModel(competitive: true, record: game)
        XCTAssertFalse(MoveList.step(.leftArrow, modifiers: [], voiceOver: false, model: live))
        XCTAssertFalse(live.isReviewing)
        game.agreeDraw()
        let finished = GameModel(competitive: true, record: game)
        XCTAssertTrue(MoveList.step(.leftArrow, modifiers: [], voiceOver: false, model: finished))
        XCTAssertTrue(MoveList.step(.rightArrow, modifiers: [], voiceOver: false, model: finished))
        XCTAssertFalse(MoveList.step(.rightArrow, modifiers: [], voiceOver: false, model: finished))
        XCTAssertEqual(finished.reviewPly, 2)
    }

    @MainActor
    func testPromotionBlocksHistoryUntilMoveCompletes() async throws {
        let settings = AppSettings.shared
        let saved = (settings.autoQueen, settings.soundsEnabled, settings.learnOpeningMoves)
        defer { (settings.autoQueen, settings.soundsEnabled, settings.learnOpeningMoves) = saved }
        settings.autoQueen = false
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false
        var game = GameRecord(start: try XCTUnwrap(Position(fen: "4k3/P7/8/8/8/8/8/4K3 b - - 0 1")))
        let move = try XCTUnwrap(game.current.legalMoves().first { $0.uci == "e8e7" })
        XCTAssertTrue(game.play(move))
        let model = GameModel(competitive: false, record: game, human: .white) { _ in }
        model.tap(try XCTUnwrap(Sq.parse("a7")))
        model.tap(try XCTUnwrap(Sq.parse("a8")))
        XCTAssertNotNil(model.promotionChoices)
        XCTAssertFalse(MoveList.step(.leftArrow, modifiers: [], voiceOver: false, model: model))
        XCTAssertFalse(model.canOpenAnalysis)
        // Simulate already-dispatched actions from Previous (Command-Left),
        // the latest SAN button and Resume, even with disabled controls.
        for target: Int? in [0, 1, nil] {
            model.reviewMove(target)
            XCTAssertNotNil(model.promotionChoices)
            XCTAssertFalse(model.isReviewing)
            XCTAssertEqual(model.position.fen, game.current.fen)
        }

        // Knight promotion ends the game without an engine reply.
        model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "a7a8n" }))
        XCTAssertNil(model.promotionChoices)
        XCTAssertTrue(model.canOpenAnalysis)
        XCTAssertTrue(MoveList.step(.leftArrow, modifiers: [], voiceOver: false, model: model))
        XCTAssertEqual(model.reviewPly, 1)
        model.reviewMove(0)
        XCTAssertEqual(model.reviewPly, 0)
    }
}
#endif
