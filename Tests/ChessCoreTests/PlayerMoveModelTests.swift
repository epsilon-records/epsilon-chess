import XCTest
@testable import ChessCore
final class PlayerMoveModelTests: XCTestCase {
    func testEmpiricalDistribution() {
        var model = PlayerMoveModel()
        let p = Position.start
        let e4 = p.legalMoves().first { $0.uci == "e2e4" }!
        let d4 = p.legalMoves().first { $0.uci == "d2d4" }!
        XCTAssertTrue(model.distribution(in: p).isEmpty)
        model.observe(position: p, move: e4)
        model.observe(position: p, move: e4)
        model.observe(position: p, move: d4)
        model.observe(position: p, move: Move(from: 0, to: 63))
        XCTAssertEqual(model.distribution(in: p), ["e2e4": 2.0 / 3.0, "d2d4": 1.0 / 3.0])
    }
}
