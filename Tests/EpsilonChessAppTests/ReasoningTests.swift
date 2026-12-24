#if os(macOS)
@testable import ChessCore
import XCTest
@testable import EpsilonChessApp

final class ReasoningTests: XCTestCase {
    func testSearchUsesLineStarter() {
        for mover in PieceColor.allCases {
            let own = Reasoning(side: mover)
            let other = Reasoning(side: mover.opposite)
            XCTAssertEqual(own.search("+1.4", mover: mover), "+1.4")
            XCTAssertEqual(other.search("+1.4", mover: mover), "-1.4")
            XCTAssertEqual(other.search("1.40", mover: mover), "-1.40")
            XCTAssertEqual(other.search("-0.32", mover: mover), "+0.32")
            XCTAssertEqual(other.search("mate in 3", mover: mover), "mated in 3")
            XCTAssertEqual(other.search("mated in 2", mover: mover), "mate in 2")
            XCTAssertEqual(own.search("mate in 3", mover: mover), "mate in 3")
            XCTAssertEqual(other.search("-0.0", mover: mover), "0.0")
            XCTAssertEqual(own.search("+0.0", mover: mover), "0.0")
            XCTAssertEqual(other.search("draw", mover: mover), "Draw")
            XCTAssertNil(other.search(nil, mover: mover))
            XCTAssertNil(other.search("unknown", mover: mover))
            XCTAssertEqual(
                other.trace("Nf3 (+0.4) or e4 (-0.1), evaluation +0.4.", mover: mover),
                "Nf3 (-0.4) or e4 (+0.1), evaluation -0.4.")
            XCTAssertEqual(
                other.trace("Qh4+ forces mate in 2.", mover: mover),
                "Qh4+ forces mate in 2 for \(mover.name).")
        }
    }

    func testBlackDecisionStaysWithItsBoardAfterWhiteReply() throws {
        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 *").game
        let before = try XCTUnwrap(game.position(atPly: 1))
        let after = try XCTUnwrap(game.position(atPly: 2))
        let note = StepNote(step: .verification, text: "evaluation +0.3.", decisive: false)
        let decision = Decision(
            move: game.moves[1], san: "e5", source: .quiet, summary: "e5",
            notes: [note], line: "e5", evaluation: "+0.3")
        let choice = RecordedChoice(decision: decision, before: before, after: after)
        XCTAssertEqual(choice.mover, .black)
        XCTAssertTrue(choice.explanation(for: .white).contains("-0.3"))
        XCTAssertTrue(choice.explanation(for: .black).contains("+0.3"))
        XCTAssertEqual(choice.after.sideToMove, .white)
        XCTAssertNotEqual(choice.after.fen, game.current.fen)
        XCTAssertNil(choice.after.reading?.blackTarget)
        XCTAssertEqual(game.current.reading?.blackTarget, "pawn on e5")
    }

    func testMinorPieceGuidanceFollowsEngineSide() throws {
        for turn in ["w", "b"] {
            let position = try XCTUnwrap(Position(fen: "6k1/p7/8/4N1N1/8/8/8/4K3 \(turn) - - 0 1"))
            let reading = try XCTUnwrap(position.reading)
            let plan = try XCTUnwrap(reading.whiteMinorPlan)
            XCTAssertTrue(plan.contains("knights on e5 and g5"))
            XCTAssertTrue(Reasoning(side: .white).outlook(reading).contains(plan))
            XCTAssertFalse(Reasoning(side: .black).outlook(reading).contains(plan))
        }
    }

    func testStaticScoresIgnoreTurn() throws {
        for turn in ["w", "b"] {
            let position = try XCTUnwrap(Position(fen: "4k3/6pp/2P5/8/8/8/8/4K3 \(turn) - - 0 1"))
            let reading = try XCTUnwrap(position.reading)
            XCTAssertEqual(Reasoning(side: .white).scores(reading), "Position +72 cp · Material -115 cp")
            XCTAssertEqual(Reasoning(side: .black).scores(reading), "Position -72 cp · Material +115 cp")
        }
        let start = try XCTUnwrap(Position.start.reading)
        XCTAssertEqual(Reasoning(side: .black).scores(start), "Position 0 cp · Material 0 cp")
    }

    @MainActor
    func testReasoningFollowsEngineAcrossReviewAndBoardFlips() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 Nc6 *").game
        let model = GameModel(competitive: false, record: game)
        XCTAssertEqual(model.reasoningSide, .black)
        model.flipped.toggle()
        model.reviewMove(3)
        XCTAssertEqual(model.reasoningSide, .black)
        let historical = try XCTUnwrap(model.displayedReading)
        XCTAssertTrue(Reasoning(side: .black).outlook(historical).contains("Black’s pawn on e5 is under attack"))
        XCTAssertTrue(Reasoning(side: .white).outlook(historical).contains("White attacks Black’s pawn on e5"))
        model.reviewMove(2)
        XCTAssertNil(model.displayedReading?.blackTarget)
        model.reviewMove(nil)
        XCTAssertEqual(model.reasoningSide, .black)
        let whiteEngine = GameModel(competitive: false, record: game, human: .black, requestReply: { _ in })
        XCTAssertEqual(whiteEngine.reasoningSide, .white)
        XCTAssertTrue(model.flipped)
        XCTAssertEqual(model.position.fen, game.current.fen)
        let competitive = GameModel(competitive: true, record: game)
        competitive.reviewMove(3)
        XCTAssertNil(competitive.displayedReading)
    }
}
#endif
