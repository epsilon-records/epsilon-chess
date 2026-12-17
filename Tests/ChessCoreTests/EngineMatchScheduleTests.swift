import XCTest
@testable import ChessCore

final class EngineMatchScheduleTests: XCTestCase {
    func testFirstEngineAlternatesColorsAcrossGames() {
        let expected: [PieceColor] = [.white, .black, .white, .black, .white, .black]
        let actual = expected.indices.map { EngineMatchSchedule.firstEngineColor(gameIndex: $0) }
        XCTAssertEqual(actual, expected)
    }

    func testNegativeGameIndexIsHandledDeterministically() {
        XCTAssertEqual(EngineMatchSchedule.firstEngineColor(gameIndex: -1), .black)
    }
}
