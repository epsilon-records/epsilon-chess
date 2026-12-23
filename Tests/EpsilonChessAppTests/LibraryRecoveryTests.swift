#if os(macOS)
import XCTest
@testable import EpsilonChessApp

/// Drops library writes, like a process that dies after publishing the recovery
/// file but before preferences are saved.
private final class InterruptedDefaults: UserDefaults, @unchecked Sendable {
    var interrupted = false
    override func set(_ value: Any?, forKey key: String) {
        if interrupted, key == "archivedGames.v2" { return }
        super.set(value, forKey: key)
    }
}

final class LibraryRecoveryTests: XCTestCase {
    private var suite = ""
    private var folder = URL(fileURLWithPath: "/")
    private var file: URL { folder.appendingPathComponent("support/library-recovery.json") }
    private var export: URL { folder.appendingPathComponent("export.json") }

    override func setUpWithError() throws {
        suite = UUID().uuidString
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: folder)
    }

    private func games(_ count: Int, pgnBytes: Int = 4) -> [ArchivedGame] {
        (0..<count).map {
            ArchivedGame(
                id: "game-\($0)", playedAt: .distantPast, result: "draw", timeControl: nil,
                pgn: String(repeating: "x", count: pgnBytes), engineMatch: $0 % 2 == 0)
        }
    }

    @MainActor private func open(_ defaults: UserDefaults) -> (GameStorage, [ArchivedGame]) {
        let storage = GameStorage(defaults, recoveryURL: file)
        return (storage, storage.loadLibrary())
    }

    @MainActor
    func testInterruptedMigrationAndLaterWriteKeepBothCopies() async throws {
        let defaults = try XCTUnwrap(InterruptedDefaults(suiteName: suite))
        let legacy = try JSONEncoder().encode(games(2))
        defaults.set(legacy, forKey: "archivedGames.v1")

        // First pass interrupts the migration, second an update of an existing v2.
        for (count, survivors) in [(3, 2), (4, 3)] {
            defaults.interrupted = true
            let (storage, _) = open(defaults)
            let before = defaults.data(forKey: "archivedGames.v2")
            let next = try storage.encodeLibrary(games(count))
            XCTAssertFalse(storage.write(next, to: .currentLibrary))
            XCTAssertFalse(storage.write(nil, to: .active))
            XCTAssertEqual(try Data(contentsOf: file), next)
            XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), before)
            defaults.interrupted = false

            let (reopened, loaded) = open(defaults)
            XCTAssertEqual(loaded.count, survivors)
            XCTAssertEqual(reopened.blocked, [.recovery])
            // Further writes must not replace either candidate.
            XCTAssertFalse(reopened.write(try reopened.encodeLibrary([]), to: .currentLibrary))
            XCTAssertEqual(try Data(contentsOf: file), next)
            XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), before)
            if before != nil {
                XCTAssertThrowsError(try reopened.recoverLibrary(afterExportTo: nil))
                try reopened.export(.currentLibrary, to: export)
                XCTAssertEqual(try Data(contentsOf: export), before)
            }
            try reopened.recoverLibrary(afterExportTo: before == nil ? nil : export)
            XCTAssertFalse(reopened.canSave())
            let (recovered, all) = open(defaults)
            XCTAssertTrue(recovered.canSave())
            XCTAssertEqual(all.count, count)
            XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), legacy)
        }
    }

    @MainActor
    func testLostPreferencesRestoreBothFormatsWithoutReplacingDivergentLegacy() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let legacy = try JSONEncoder().encode(games(2))
        defaults.set(legacy, forKey: "archivedGames.v1")
        let (storage, _) = open(defaults)
        XCTAssertTrue(storage.write(try storage.encodeLibrary(games(3)), to: .currentLibrary))
        let saved = try Data(contentsOf: file)
        defaults.removePersistentDomain(forName: suite)

        let other = Data("[]".utf8)
        defaults.set(other, forKey: "archivedGames.v1")
        try open(defaults).0.recoverLibrary(afterExportTo: nil)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), other)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), saved)
        XCTAssertTrue(open(defaults).0.legacyChanged)
        defaults.removePersistentDomain(forName: suite)

        let (empty, none) = open(defaults)
        XCTAssertTrue(none.isEmpty)
        XCTAssertFalse(empty.canSave())
        try empty.recoverLibrary(afterExportTo: nil)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), legacy)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), saved)
        let (recovered, all) = open(defaults)
        XCTAssertTrue(recovered.canSave())
        XCTAssertEqual(all.count, 3)
    }

    @MainActor
    func testRecoveryFileFailuresPauseWritesAndProtectTheFile() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        // A file where the support folder belongs makes every publication fail.
        let support = file.deletingLastPathComponent()
        try Data().write(to: support)
        let blocked = GameStorage(defaults, recoveryURL: file)
        XCTAssertFalse(blocked.write(try blocked.encodeLibrary(games(1)), to: .currentLibrary))
        XCTAssertNotNil(blocked.recoveryError)
        XCTAssertNil(defaults.object(forKey: "archivedGames.v2"))
        try FileManager.default.removeItem(at: support)

        let (storage, _) = open(defaults)
        XCTAssertTrue(storage.write(try storage.encodeLibrary(games(1)), to: .currentLibrary))
        let primary = try XCTUnwrap(defaults.data(forKey: "archivedGames.v2"))
        XCTAssertThrowsError(try storage.export(.currentLibrary, to: file))
        XCTAssertThrowsError(try storage.rollbackLibrary(afterExportTo: file))
        XCTAssertEqual(try Data(contentsOf: file), primary)

        // Another writer or damage changed the file. Never overwrite it.
        let damaged = Data("{".utf8)
        try damaged.write(to: file)
        XCTAssertFalse(storage.write(try storage.encodeLibrary(games(2)), to: .currentLibrary))
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), primary)
        let (reopened, _) = open(defaults)
        XCTAssertThrowsError(try reopened.recoverLibrary(afterExportTo: nil))
        XCTAssertThrowsError(try reopened.resetAfterExport(.recovery, url: file))
        try reopened.export(.recovery, to: export)
        XCTAssertEqual(try Data(contentsOf: export), damaged)
        try reopened.resetAfterExport(.recovery, url: export)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let (clean, kept) = open(defaults)
        XCTAssertEqual(kept.count, 1)
        XCTAssertTrue(clean.write(try clean.encodeLibrary(games(2)), to: .currentLibrary))
        XCTAssertEqual(try Data(contentsOf: file), defaults.data(forKey: "archivedGames.v2"))
    }

    /// Reports cost without a timing limit. Also confirms that a separate process
    /// reads the largest value back intact.
    @MainActor
    func testLargeLibraryWriteCost() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(try JSONEncoder().encode(games(400, pgnBytes: 1024)), forKey: "archivedGames.v1")
        let (storage, _) = open(defaults)
        let clock = ContinuousClock()
        for count in [402, 1000, 5000] {
            let entries = games(count, pgnBytes: 1024)
            var encode = [Duration](), save = [Duration]()
            for _ in 0..<5 {
                var data = Data()
                encode.append(try clock.measure { data = try storage.encodeLibrary(entries) })
                var saved = false
                save.append(clock.measure { saved = storage.write(data, to: .currentLibrary) })
                XCTAssertTrue(saved)
            }
            print(
                "LIBRARY_COST games=\(count) bytes=\(try Data(contentsOf: file).count)",
                "encode_median=\(encode.sorted()[2]) save_median=\(save.sorted()[2]) save_max=\(save.max()!)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["export", suite, export.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let domain =
            try PropertyListSerialization.propertyList(
                from: Data(contentsOf: export), format: nil) as? [String: Any]
        XCTAssertEqual(domain?["archivedGames.v2"] as? Data, try Data(contentsOf: file))
    }
}
#endif
