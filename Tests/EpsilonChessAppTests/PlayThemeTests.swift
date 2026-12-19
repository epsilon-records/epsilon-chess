#if os(macOS)
import XCTest
@testable import EpsilonChessApp

final class PlayThemeTests: XCTestCase {
    @MainActor
    func testThemeSwitchingAndReset() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("dark", forKey: "appearanceMode")
        defaults.set("wood", forKey: "boardTheme")
        defaults.set("diagram", forKey: "pieceStyle")
        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.usesInk)
        settings.appTheme = .classic
        let restored = AppSettings(defaults: defaults)
        XCTAssertFalse(restored.usesInk)
        restored.appTheme = .neobrutalism
        XCTAssertTrue(restored.usesInk)
        XCTAssertEqual(restored.appearanceMode, .dark)
        XCTAssertEqual(restored.boardTheme, .wood)
        XCTAssertEqual(restored.pieceStyle, .diagram)
        restored.appTheme = .classic
        restored.restoreDefaults()
        XCTAssertTrue(restored.usesInk)
        XCTAssertEqual(AppSettings(defaults: defaults).appTheme, .neobrutalism)
        XCTAssertEqual(restored.appearanceMode, .system)
    }
}
#endif
