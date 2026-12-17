import XCTest
@testable import ChessCore
final class CounterfactualTests: XCTestCase {
    func testIndependentBranch() {
        var game = GameRecord()
        XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == "e2e4" }!))
        let alternative = Position.start.legalMoves().first { $0.uci == "d2d4" }!
        let result = Counterfactual.simulate(from: game, atPly: 0, alternative: alternative, maxPlies: 2) {
            $0.legalMoves().first { $0.uci == "d7d5" }
        }
        XCTAssertEqual(result?.moves.map(\.uci), ["d2d4", "d7d5"])
        XCTAssertEqual(game.moves.map(\.uci), ["e2e4"])
        XCTAssertNil(Counterfactual.simulate(from: game, atPly: 0, alternative: alternative, maxPlies: 0) { _ in nil })
    }
}
