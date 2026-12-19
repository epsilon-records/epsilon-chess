#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class ConsensusAccessTests: XCTestCase {
    @MainActor
    func testComparisonRequiresIdleNoncompetitivePlayablePosition() async throws {
        XCTAssertFalse(GameModel(competitive: true, record: GameRecord()).canCompareEngines)
        let model = GameModel(competitive: false, record: GameRecord())
        XCTAssertTrue(model.canCompareEngines)
        let settings = AppSettings.shared
        let previous = settings.confirmMove
        defer { settings.confirmMove = previous }
        settings.confirmMove = true
        model.tap(12)
        model.tap(28)
        XCTAssertNotNil(model.pendingMove)
        XCTAssertFalse(model.canCompareEngines)
        model.cancelPendingMove()
        XCTAssertTrue(model.canCompareEngines)
        let mate = try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game
        XCTAssertFalse(GameModel(competitive: false, record: mate).canCompareEngines)
    }
}
#endif
