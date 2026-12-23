import XCTest
@testable import ChessCore

final class EngineConsensusTests: XCTestCase {
    private func opinion(_ id: String, _ uci: String, _ score: String?, _ p: Position) -> EngineOpinion {
        EngineOpinion(engineID: id, move: p.legalMoves().first { $0.uci == uci }!, evaluation: score)
    }

    func testAgreementAndSpread() {
        let p = Position.start
        let result = EngineConsensus(
            position: p,
            opinions: [
                opinion("a", "e2e4", "0.5", p),
                opinion("b", "e2e4", "0.25", p),
                opinion("c", "d2d4", "-0.25", p),
            ])
        XCTAssertEqual(result.moveVotes, ["e2e4": 2, "d2d4": 1])
        XCTAssertEqual(result.agreement, 2.0 / 3.0)
        XCTAssertEqual(result.whiteScoreSpread, 0.75)
    }

    func testBlackPerspectiveAndMateExclusion() throws {
        let p = try XCTUnwrap(Position(fen: "4k3/8/8/8/8/8/4P3/4K3 b - - 0 1"))
        let result = EngineConsensus(
            position: p,
            opinions: [
                opinion("a", "e8d8", "1.5", p),
                opinion("b", "e8d8", "mate in 3", p),
            ])
        XCTAssertEqual(result.whiteScores, ["a": -1.5])
        XCTAssertNil(result.whiteScoreSpread)
        XCTAssertEqual(result.agreement, 1)
    }

    func testDuplicateAndIllegalOpinionsExcluded() {
        let p = Position.start
        let a = opinion("a", "e2e4", "0.5", p)
        let bad = EngineOpinion(engineID: "bad", move: Move(from: 0, to: 63), evaluation: "100")
        let result = EngineConsensus(position: p, opinions: [a, a, bad])
        XCTAssertTrue(result.opinions.isEmpty)
        XCTAssertNil(result.agreement)
    }
}
