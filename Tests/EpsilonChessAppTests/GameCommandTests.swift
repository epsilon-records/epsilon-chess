#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class GameCommandTests: XCTestCase {
    @MainActor
    func testAnalysisAvailability() async throws {
        let active = try PGNImporter.importGame("1. e4 e5 *").game
        let live = GameModel(competitive: true, record: active)
        XCTAssertFalse(live.canRequestHint)
        XCTAssertFalse(live.canOpenAnalysis)
        live.startAnalysis()
        XCTAssertFalse(live.isAnalyzing)

        let local = GameModel(competitive: false, record: active)
        XCTAssertTrue(local.canRequestHint)
        XCTAssertTrue(local.canOpenAnalysis)
        local.reviewMove(1)
        XCTAssertFalse(local.canRequestHint)
        XCTAssertTrue(local.canOpenAnalysis)
        XCTAssertFalse(local.canResign)

        let completed = try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game
        XCTAssertTrue(GameModel(competitive: true, record: completed).canOpenAnalysis)
    }
}
#endif
