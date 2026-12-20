#if os(macOS)
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class PlayThemeTests: XCTestCase {
    @MainActor
    func testPairedClockStatesKeepToolbarSize() async throws {
        let settings = AppSettings.shared
        let previous = settings.appTheme
        defer { settings.appTheme = previous }

        for theme in AppTheme.allCases {
            settings.appTheme = theme
            for running in [false, true] {
                for seconds in [10800.0, 10, 9.9, 0] {
                    let clock = TournamentFace(color: running ? .white : .black,
                                               title: running ? "White" : "Black",
                                               seconds: seconds, running: running, expired: seconds == 0)
                    XCTAssertEqual(clock.inkFill, seconds < 10 ? PlayInk.coral :
                                   (running ? PlayInk.mint : PlayInk.paper))
                    let renderer = ImageRenderer(content: clock)
                    renderer.scale = 1
                    let image = try XCTUnwrap(renderer.cgImage)
                    XCTAssertEqual(image.width, 174)
                    XCTAssertEqual(image.height, 34)
                }
            }
        }
    }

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
