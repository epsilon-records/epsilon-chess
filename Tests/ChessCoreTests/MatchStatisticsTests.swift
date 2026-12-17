import XCTest
@testable import ChessCore
final class MatchStatisticsTests: XCTestCase {
    func testBalancedAndExtreme() {
        let s = MatchStatistics(wins: 3, draws: 2, losses: 3)!
        XCTAssertEqual(s.score, 0.5)
        XCTAssertEqual(s.eloDifference, 0)
        XCTAssertNil(MatchStatistics(wins: 10, draws: 0, losses: 0)?.eloDifference)
        XCTAssertNil(MatchStatistics(wins: 0, draws: 0, losses: 0)?.score)
        XCTAssertNil(MatchStatistics(wins: -1, draws: 0, losses: 0))
    }
}
