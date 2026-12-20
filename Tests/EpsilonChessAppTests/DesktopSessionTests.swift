#if os(macOS)
import ChessCore
import XCTest
import Darwin
@testable import EpsilonChessApp

final class DesktopSessionTests: XCTestCase {
    @MainActor
    func testGameColumnsFillWindowAndKeepSquareBoard() async {
        for size in [CGSize(width: 880, height: 520), CGSize(width: 960, height: 560),
                     CGSize(width: 1240, height: 700), CGSize(width: 1800, height: 875)] {
            let layout = GameColumns(size: size)
            XCTAssertEqual(layout.gap, size.width <= 960 ? 5 : 10)
            XCTAssertEqual(layout.history + layout.board + layout.reasoning + 2 * layout.gap, size.width)
            XCTAssertGreaterThanOrEqual(layout.history, 240)
            XCTAssertGreaterThanOrEqual(layout.reasoning, 260)
            XCTAssertEqual(layout.board, min(size.width - 510, size.height - BoardView.toolbarHeight))
            XCTAssertEqual(layout.openingBelowBoard, size.height - layout.board - BoardView.toolbarHeight >= 36)
        }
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
