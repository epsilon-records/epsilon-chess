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
            (.interrupted, #"{"version":2,"moves":["#),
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

    @MainActor
    func testNonDataValueCanBeResetOnlyAfterMatchingExport() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let values: [Any] = ["text", 7, ["nested": ["a", "b"], "other": Data([1])] as [String: Any]]
        for value in values {
            defaults.set(value, forKey: "savedCurrentGame")
            let storage = GameStorage(defaults)
            XCTAssertEqual(storage.blocked, [.active])
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try PropertyListSerialization.data(fromPropertyList: ["different"], format: .binary, options: 0).write(
                to: url)
            XCTAssertThrowsError(try storage.resetAfterExport(.active, url: url))
            try storage.export(.active, to: url)
            defaults.set("changed", forKey: "savedCurrentGame")
            XCTAssertThrowsError(try storage.resetAfterExport(.active, url: url))
            XCTAssertEqual(defaults.string(forKey: "savedCurrentGame"), "changed")
            defaults.set(value, forKey: "savedCurrentGame")
            try storage.resetAfterExport(.active, url: url)
            XCTAssertNil(defaults.object(forKey: "savedCurrentGame"))
            XCTAssertTrue(GameStorage(defaults).canSave())
        }
    }

    @MainActor
    func testReplacingUnsavedFinishedGameAsksButSavedOneDoesNot() async throws {
        for paused in [false, true] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            if paused { defaults.set(Data("{".utf8), forKey: "interruptedMatch.v1") }
            let model = GameModel(competitive: false, defaults: defaults)
            let clock = model.preferredTimeControl
            defer { model.preferredTimeControl = clock }
            model.preferredTimeControl = nil
            model.newLocalGame()
            for uci in ["f2f3", "e7e5", "g2g4", "d8h4"] {
                model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci }))
                // A saved unfinished game survives a match. An unsaved one needs a question.
                var asked = false
                XCTAssertEqual(
                    model.permitsMatchStart {
                        asked = true; return false
                    }, !paused)
                XCTAssertEqual(asked, paused)
            }
            XCTAssertEqual(model.result?.kind, "checkmate")
            XCTAssertEqual(model.isCurrentGameSaved, !paused)
            var prompts = 0
            try model.importPGN(
                read: { "1. d4 1-0" },
                confirm: {
                    prompts += 1; return false
                })
            XCTAssertEqual(prompts, paused ? 1 : 0)
            XCTAssertEqual(model.record.moves.count, paused ? 4 : 1)
            try model.importPGN(
                read: { "1. c4 1-0" },
                confirm: {
                    prompts += 1; return true
                })
            XCTAssertEqual(prompts, paused ? 2 : 0)
            XCTAssertEqual(model.record.sanMoves, ["c4"])
        }
    }
}
#endif
