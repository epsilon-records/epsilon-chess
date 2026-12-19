#if os(macOS)
import XCTest
@testable import EpsilonChessApp

final class GameStorageTests: XCTestCase {
    @MainActor
    func testQuarantineSurvivesSaveDeleteRelaunchAndExport() async throws {
        for (slot, input) in [
            (GameStorage.Slot.library, "[{\"id\":"),
            (.library, #"{"version":99}"#),
            (.active, "{"),
            (.active, #"{"version":99,"humanColor":0,"moves":[]}"#),
            (.active, #"{"version":2,"humanColor":0,"moves":["e2e5"]}"#),
            (.interrupted, #"{"version":2,"moves":["#)
        ] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let bytes = Data(input.utf8)
            defaults.set(Data(#"{"version":2,"humanColor":0,"moves":[]}"#.utf8), forKey: "savedCurrentGame")
            defaults.set(bytes, forKey: slot.rawValue)
            let before = defaults.persistentDomain(forName: suite) as? [String: Data]
            let model = GameModel(competitive: false, defaults: defaults)
            model.newLocalGame()
            try model.importPGN(read: { "1.e4 1-0" }, confirm: { true })
            model.deleteArchivedGame(id: "missing")
            XCTAssertEqual(defaults.persistentDomain(forName: suite) as? [String: Data], before)
            let reopened = GameModel(competitive: false, defaults: defaults)
            XCTAssertEqual(reopened.storage.blocked, [slot])
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try reopened.storage.export(slot, to: url)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            try Data().write(to: url)
            XCTAssertThrowsError(try reopened.storage.resetAfterExport(slot, url: url))
            XCTAssertEqual(defaults.data(forKey: slot.rawValue), bytes)
            try reopened.storage.export(slot, to: url)
            try reopened.storage.resetAfterExport(slot, url: url)
            XCTAssertNil(defaults.object(forKey: slot.rawValue))
            XCTAssertFalse(reopened.storage.canSave())
            XCTAssertTrue(GameModel(competitive: false, defaults: defaults).storage.canSave())
        }
    }

    @MainActor
    func testStaleWriterCannotOverwriteInterruptedUpdate() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = GameStorage(defaults)
        let bytes = Data("[".utf8)
        defaults.set(bytes, forKey: "archivedGames.v1")
        XCTAssertFalse(storage.write(nil, to: .library))
        XCTAssertTrue(storage.needsRestart)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), bytes)
    }
}
#endif
