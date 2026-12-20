#if os(macOS)
import ChessCore
import XCTest
import Darwin
@testable import EpsilonChessApp

final class DesktopSessionTests: XCTestCase {
    @MainActor
    func testGameColumnsFillWindowAndKeepSquareBoard() async {
        for width: CGFloat in [880, 960, 1240, 1800] {
            for height: CGFloat in [478, 520, 558, 560, 678, 700, 738, 875, 1150] {
                let layout = GameColumns(size: CGSize(width: width, height: height))
                XCTAssertEqual(layout.board, min(width, height - BoardView.toolbarHeight))
                let occupied = layout.history + layout.board + layout.reasoning
                switch layout.panels {
                case .split:
                    XCTAssertEqual(occupied + 2 * layout.gap, width)
                    XCTAssertGreaterThanOrEqual(layout.history, 208)
                    XCTAssertGreaterThanOrEqual(layout.reasoning, 208)
                case .stacked:
                    XCTAssertEqual(occupied + layout.gap, width)
                    XCTAssertGreaterThanOrEqual(layout.history, 240)
                case .popover:
                    XCTAssertEqual(occupied, layout.board)
                    XCTAssertLessThan(width - layout.board, 244)
                }
            }
        }
        XCTAssertEqual(GameColumns(size: CGSize(width: 960, height: 558)).panels, .split)
        XCTAssertEqual(GameColumns(size: CGSize(width: 960, height: 738)).panels, .stacked)
        XCTAssertEqual(GameColumns(size: CGSize(width: 960, height: 820)).panels, .popover)
    }

    @MainActor
    func testExclusiveWriterReleasesWithoutUnlinking() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let first = try DesktopSession.acquire(at: path)
        XCTAssertThrowsError(try DesktopSession.acquire(at: path)) { error in
            XCTAssertEqual((error as? POSIXError)?.code, .EAGAIN)
        }
        XCTAssertEqual(close(first), 0)
        let second = try DesktopSession.acquire(at: path)
        XCTAssertEqual(close(second), 0)
    }

    @MainActor
    func testRestoresLocalGameDespiteLegacyInterfacePreference() async throws {
        let defaults = UserDefaults.standard
        let keys = ["desktopInterface", "savedCurrentGame", "interruptedMatch.v1", "archivedGames.v1", "archivedGames.v2"]
        let original = keys.map { defaults.object(forKey: $0) }
        let settings = AppSettings.shared
        let saved = (settings.confirmMove, settings.timeControlCode, settings.soundsEnabled, settings.learnOpeningMoves)
        defer {
            for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
            (settings.confirmMove, settings.timeControlCode, settings.soundsEnabled, settings.learnOpeningMoves) = saved
        }
        for key in keys { defaults.removeObject(forKey: key) }
        settings.confirmMove = false
        settings.timeControl = nil
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false

        let previous = GameModel(competitive: false)
        previous.newLocalGame()
        previous.tap(try XCTUnwrap(Sq.parse("e2")))
        previous.tap(try XCTUnwrap(Sq.parse("e4")))

        defaults.set("rune", forKey: "desktopInterface")
        let upgraded = GameModel(competitive: false)
        XCTAssertEqual(upgraded.position.fen, previous.position.fen)
        XCTAssertTrue(upgraded.isLocalTwoPlayer)
        upgraded.tap(try XCTUnwrap(Sq.parse("e7")))
        upgraded.tap(try XCTUnwrap(Sq.parse("e5")))
        XCTAssertEqual(upgraded.record.sanMoves, ["e4", "e5"])
        let resumed = GameModel(competitive: false)
        XCTAssertEqual(resumed.position.fen, upgraded.position.fen)
        XCTAssertEqual(resumed.record.sanMoves, ["e4", "e5"])
        XCTAssertTrue(resumed.isLocalTwoPlayer)
        XCTAssertEqual(defaults.object(forKey: "archivedGames.v2") as? Data, nil)
    }
}
#endif
