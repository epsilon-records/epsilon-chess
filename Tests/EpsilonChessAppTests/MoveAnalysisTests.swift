#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class MoveAnalysisTests: XCTestCase {
    private func decision(_ position: Position, _ uci: String, _ score: String?) throws -> Decision {
        let move = try XCTUnwrap(position.legalMoves().first { $0.uci == uci })
        return Decision(move: move, san: position.san(move), source: .quiet,
                        summary: "", notes: [], line: "", evaluation: score)
    }

    private func review(_ before: String?, _ after: String?, best: String = "d2d4",
                        sensitivity: AnalysisSensitivity = .standard) throws -> MoveAnalysis {
        var game = GameRecord()
        let choice = try decision(game.current, best, before)
        let played = try decision(game.current, "e2e4", nil)
        XCTAssertTrue(game.play(played.move))
        let reply = try decision(game.current, "e7e5", after)
        return try XCTUnwrap(MoveAnalysis.rows(game: game, decisions: [choice, reply],
                                               sensitivity: sensitivity).first)
    }

    func testStandardBoundariesIncludeExactCentipawnLoss() throws {
        for (score, label) in [("0.24", "Best"), ("0.25", "Inaccuracy"), ("0.59", "Inaccuracy"),
                               ("0.60", "Mistake"), ("1.49", "Mistake"), ("1.50", "Blunder")] {
            XCTAssertEqual(try review("0", score).classification, label)
        }
        XCTAssertEqual(try review("+0.7", "-0.1").classification, "Mistake")
        XCTAssertEqual(try review("-0.7", "+0.1").pawnLoss, 0)
    }

    func testSensitivityChangesThresholds() throws {
        for (score, lenient, strict) in [("0.15", "Best", "Inaccuracy"), ("0.40", "Inaccuracy", "Mistake"),
                                         ("0.80", "Mistake", "Mistake"), ("1.00", "Mistake", "Blunder"),
                                         ("2.00", "Blunder", "Blunder")] {
            XCTAssertEqual(try review("0", score, sensitivity: .lenient).classification, lenient)
            XCTAssertEqual(try review("0", score, sensitivity: .strict).classification, strict)
        }
    }

    func testMatchingMoveRemainsBestAcrossSearchScoreChanges() throws {
        let row = try review("1.2", "0.5", best: "e2e4")
        XCTAssertEqual(row.bestMove, "e4")
        XCTAssertEqual(row.classification, "Best")
        XCTAssertEqual(row.pawnLoss, 0)
    }

    func testUnratedMovesKeepRecommendation() throws {
        for score in [nil, "mate in 3", "NaN", "inf"] as [String?] {
            let row = try review("0", score)
            XCTAssertEqual(row.classification, "Unrated")
            XCTAssertNil(row.pawnLoss)
            XCTAssertEqual(row.bestMove, "d4")
            XCTAssertEqual(try review(score, "0", best: "e2e4").classification, "Unrated")
        }
    }

    func testBothSidesUseTheirOwnPreMoveRecommendation() throws {
        var game = GameRecord()
        let white = try decision(game.current, "d2d4", "0.7")
        let first = try decision(game.current, "e2e4", nil)
        XCTAssertTrue(game.play(first.move))
        let black = try decision(game.current, "c7c5", "-0.1")
        let second = try decision(game.current, "e7e5", nil)
        XCTAssertTrue(game.play(second.move))
        let next = try decision(game.current, "g1f3", "1.6")
        let rows = MoveAnalysis.rows(game: game, decisions: [white, black, next], sensitivity: .standard)
        XCTAssertEqual(rows.map(\.ply), [1, 2])
        XCTAssertEqual(rows.map(\.san), ["e4", "e5"])
        XCTAssertEqual(rows.map(\.bestMove), ["d4", "c5"])
        XCTAssertEqual(rows.map(\.classification), ["Mistake", "Blunder"])
        XCTAssertTrue(MoveAnalysis.rows(game: game, decisions: [white, black], sensitivity: .standard).isEmpty)
    }
}
#endif
