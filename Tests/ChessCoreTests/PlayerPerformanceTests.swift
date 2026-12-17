import XCTest
@testable import ChessCore
final class PlayerPerformanceTests: XCTestCase {
    func testMissingAndInvalidValues() {
        let p = PlayerPerformance(pawnLosses: [0, 1, 2, nil, .infinity, -1])
        XCTAssertEqual(p.sampleCount, 3)
        XCTAssertEqual(p.meanPawnLoss, 1)
        XCTAssertEqual(p.medianPawnLoss, 1)
        XCTAssertNil(PlayerPerformance(pawnLosses: [nil]).meanPawnLoss)
    }
}
