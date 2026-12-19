#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

@MainActor
final class EloLimitTests: XCTestCase {
    func testPlayAndMatchReceiveTheSameOptionalLimit() {
        let settings = AppSettings.shared
        let saved = settings.eloLimit
        let match = UserDefaults.standard.object(forKey: "engineMatchSettings.v1")
        defer {
            settings.eloLimit = saved
            UserDefaults.standard.set(match, forKey: "engineMatchSettings.v1")
        }
        settings.eloLimit = 1000
        XCTAssertEqual(settings.untimedLimits.eloLimit, 1000)
        var received: Int?
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { engine, _ in
            received = engine.limits.eloLimit
        }
        XCTAssertTrue(model.startEngineMatch(.defaults()))
        XCTAssertEqual(received, 1000)
        model.stopEngineMatch()
        model.newLocalGame()
        settings.eloLimit = nil
        XCTAssertNil(settings.untimedLimits.eloLimit)
    }
}
#endif
