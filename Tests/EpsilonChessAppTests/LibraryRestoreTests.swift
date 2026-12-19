#if os(macOS)
import XCTest
@testable import EpsilonChessApp

final class LibraryRestoreTests: XCTestCase {
    private var suite = ""
    private var folder = URL(fileURLWithPath: "/")
    private var support: URL { folder.appendingPathComponent("support") }
    private var file: URL { support.appendingPathComponent("library-recovery.json") }
    private var backup: URL { folder.appendingPathComponent("backup.json") }

    override func setUpWithError() throws {
        suite = UUID().uuidString
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
        try FileManager.default.removeItem(at: folder)
    }

    private func game(_ id: String, pgn: String = "1. e4 *") -> ArchivedGame {
        ArchivedGame(id: id, playedAt: .distantPast, result: "draw", timeControl: nil, pgn: pgn, engineMatch: false)
    }

    @MainActor private func open(_ defaults: UserDefaults) -> (storage: GameStorage, games: [ArchivedGame]) {
        let storage = GameStorage(defaults, recoveryURL: file)
        return (storage, storage.loadLibrary())
    }

    /// v1 holds a and b, v2 adds c. Returns the exact stored bytes.
    @MainActor private func migrate(_ defaults: UserDefaults) throws -> (v1: Data, v2: Data) {
        let legacy = try JSONEncoder().encode([game("a"), game("b")])
        defaults.set(legacy, forKey: "archivedGames.v1")
        let (storage, games) = open(defaults)
        XCTAssertTrue(storage.write(try storage.encodeLibrary(games + [game("c")]), to: .currentLibrary))
        return (legacy, try XCTUnwrap(defaults.data(forKey: "archivedGames.v2")))
    }

    private func wipe(_ defaults: UserDefaults) {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: file)
    }

    @MainActor
    func testMigratedBackupRestoresOnNewMacAndAfterLocalPlay() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let (v1, v2) = try migrate(defaults)
        try open(defaults).storage.export(.currentLibrary, to: backup)

        wipe(defaults)
        try open(defaults).storage.restoreLibrary(from: backup)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), v1)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), v2)
        XCTAssertTrue(open(defaults).storage.canSave())
        XCTAssertEqual(Set(open(defaults).games.map(\.id)), ["a", "b", "c"])

        // The new Mac already has a game of its own.
        wipe(defaults)
        let (fresh, _) = open(defaults)
        XCTAssertTrue(fresh.write(try fresh.encodeLibrary([game("local")]), to: .currentLibrary))
        try fresh.restoreLibrary(from: backup)
        XCTAssertFalse(fresh.canSave())
        let (merged, games) = open(defaults)
        XCTAssertTrue(merged.canSave())
        XCTAssertEqual(Set(games.map(\.id)), ["a", "b", "c", "local"])

        // An exported v1 list can be opened again too.
        wipe(defaults)
        try v1.write(to: backup)
        try open(defaults).storage.restoreLibrary(from: backup)
        XCTAssertEqual(Set(open(defaults).games.map(\.id)), ["a", "b"])
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), v1)
    }

    @MainActor
    func testMissingLegacyKeepsLibraryWritableAndRollbackPutsItBack() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let (v1, _) = try migrate(defaults)
        defaults.removeObject(forKey: "archivedGames.v1")
        let (storage, games) = open(defaults)
        XCTAssertEqual(games.count, 3)
        XCTAssertTrue(storage.write(try storage.encodeLibrary(games + [game("d")]), to: .currentLibrary))
        XCTAssertNil(defaults.object(forKey: "archivedGames.v1"))
        try storage.export(.currentLibrary, to: backup)
        try storage.rollbackLibrary(afterExportTo: backup)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), v1)
        XCTAssertNil(defaults.object(forKey: "archivedGames.v2"))
    }

    @MainActor
    func testOlderBuildChangesCombineWithoutLosingEitherSide() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let (_, v2) = try migrate(defaults)
        // The older build dropped a, changed b and archived d.
        let changed = game("b", pgn: "1. d4 *")
        let older = try JSONEncoder().encode([changed, game("d")])
        defaults.set(older, forKey: "archivedGames.v1")
        let (storage, games) = open(defaults)
        XCTAssertEqual(Set(games.map(\.id)), ["a", "b", "c"])
        XCTAssertFalse(storage.isLibraryUnavailable)
        XCTAssertFalse(storage.write(Data(), to: .currentLibrary))
        XCTAssertEqual(storage.warning?.canCombine, true)

        XCTAssertThrowsError(try storage.combineLibraries(afterExportTo: backup))
        try Data("{}".utf8).write(to: backup)
        XCTAssertThrowsError(try storage.combineLibraries(afterExportTo: backup))
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), v2)
        try storage.export(.currentLibrary, to: backup)
        try storage.combineLibraries(afterExportTo: backup)
        XCTAssertEqual(try Data(contentsOf: backup), v2)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), older)
        XCTAssertFalse(storage.canSave())

        let (combined, all) = open(defaults)
        XCTAssertTrue(combined.canSave())
        XCTAssertEqual(all.count, 5)
        for original in [game("a"), game("b"), game("c"), game("d")] { XCTAssertTrue(all.contains(original)) }
        XCTAssertTrue(all.contains { $0.id.hasPrefix("b|variant:") && $0.pgn == changed.pgn })
        XCTAssertEqual(Set(GameStorage.union(all, [changed]).map(\.id)), Set(all.map(\.id)))
    }

    /// The path an affected user may already have taken: export and reset v2.
    @MainActor
    func testNewerGamesReturnAfterResettingThemNextToAChangedLegacyLibrary() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let (_, v2) = try migrate(defaults)
        try open(defaults).storage.export(.currentLibrary, to: backup)
        let older = try JSONEncoder().encode([game("a"), game("b"), game("d")])
        defaults.set(older, forKey: "archivedGames.v1")
        defaults.removeObject(forKey: "archivedGames.v2")

        let (storage, _) = open(defaults)
        XCTAssertEqual(storage.blocked, [.recovery])
        try storage.recoverLibrary(afterExportTo: nil)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), v2)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), older)
        XCTAssertTrue(open(defaults).storage.canCombine)

        // The recovery file is gone as well. Only the export is left.
        defaults.removeObject(forKey: "archivedGames.v2")
        try FileManager.default.removeItem(at: file)
        try open(defaults).storage.restoreLibrary(from: backup)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), older)
        let (restored, games) = open(defaults)
        XCTAssertTrue(restored.canSave())
        XCTAssertEqual(Set(games.map(\.id)), ["a", "b", "c", "d"])
    }

    @MainActor
    func testDamagedLegacyCopyDoesNotHideLibraryAndResetTextIsAccurate() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let (_, v2) = try migrate(defaults)
        for damaged in [Data("[{".utf8), "text"] as [Any] {
            defaults.set(damaged, forKey: "archivedGames.v1")
            let (storage, games) = open(defaults)
            XCTAssertEqual(games.count, 3)
            XCTAssertEqual(storage.blocked, [.library])
            XCTAssertFalse(storage.isLibraryUnavailable)
            XCTAssertFalse(storage.canSave())
            XCTAssertTrue(storage.resetEffect(.library).contains("current library keeps its games"))
            try storage.export(.library, to: backup)
            try storage.resetAfterExport(.library, url: backup)
            let (reopened, kept) = open(defaults)
            XCTAssertTrue(reopened.canSave())
            XCTAssertEqual(kept.count, 3)
            XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), v2)
        }

        // Both preference copies are damaged and only the recovery file is intact.
        defaults.set(Data("[{".utf8), forKey: "archivedGames.v1")
        defaults.set(Data("{".utf8), forKey: "archivedGames.v2")
        let (storage, none) = open(defaults)
        XCTAssertTrue(none.isEmpty)
        XCTAssertTrue(storage.isLibraryUnavailable)
        XCTAssertTrue(storage.resetEffect(.currentLibrary).contains("restore the library from the recovery file"))
        XCTAssertTrue(storage.resetEffect(.recovery).contains("only current library"))
        XCTAssertThrowsError(try storage.recoverLibrary(afterExportTo: nil))
        try storage.export(.currentLibrary, to: backup)
        try storage.recoverLibrary(afterExportTo: backup)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), v2)
        XCTAssertEqual(open(defaults).games.count, 3)
    }

    @MainActor
    func testWriteFailureKeepsBytesAndOffersExportLocationAndWayOut() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let (_, v2) = try migrate(defaults)
        let (storage, games) = open(defaults)
        let next = try storage.encodeLibrary(games + [game("d")])
        // The file stays readable, so the failure happens while replacing it.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: support.path)
        XCTAssertNil(storage.warning)
        XCTAssertFalse(storage.write(next, to: .currentLibrary))
        XCTAssertNotNil(storage.recoveryError)
        XCTAssertFalse(storage.canSave())
        XCTAssertEqual(try Data(contentsOf: file), v2)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), v2)
        XCTAssertEqual(storage.warning?.recoveryLocation, file)
        XCTAssertEqual(storage.warning?.canContinueWithoutRecovery, true)

        storage.continueWithoutRecovery()
        XCTAssertTrue(storage.write(next, to: .currentLibrary))
        XCTAssertEqual(try Data(contentsOf: file), v2)
        XCTAssertEqual(storage.warning?.canContinueWithoutRecovery, false)
        try storage.export(.currentLibrary, to: backup)
        XCTAssertThrowsError(try storage.rollbackLibrary(afterExportTo: backup))
        XCTAssertEqual(try Data(contentsOf: backup), next)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), next)
        XCTAssertEqual(try Data(contentsOf: file), v2)
        XCTAssertTrue(storage.canSave())
        // Once readable again, the older file is offered, never dropped.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
        let (reopened, kept) = open(defaults)
        XCTAssertEqual(kept.count, 4)
        XCTAssertEqual(reopened.blocked, [.recovery])
        let comparison = try XCTUnwrap(reopened.recoveryComparison).components(separatedBy: "\n")
        XCTAssertTrue(comparison[0].hasPrefix("Recovery file: 3 games, latest "), comparison[0])
        XCTAssertTrue(comparison[1].hasPrefix("Current library: 4 games, latest "), comparison[1])
        XCTAssertEqual(comparison[2], "Only in the recovery file: 0.")
        XCTAssertEqual(comparison[3], "Only in the current library: 1.")
        XCTAssertTrue(reopened.resetEffect(.recovery).contains(comparison[3]))
    }

    /// 0.2.0 and 0.2.1 do not know the PGN version and drop it when they save.
    @MainActor
    func testCombiningIgnoresAPGNVersionDroppedByAnOlderBuild() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let plain = [game("a"), game("b")]
        let versioned = plain.map { game -> ArchivedGame in
            var copy = game
            copy.pgnVersion = 2
            return copy
        }
        defaults.set(try JSONEncoder().encode(versioned), forKey: "archivedGames.v1")
        let (storage, games) = open(defaults)
        XCTAssertTrue(storage.write(try storage.encodeLibrary(games + [game("c")]), to: .currentLibrary))
        defaults.set(try JSONEncoder().encode(plain + [game("d")]), forKey: "archivedGames.v1")
        let (changed, _) = open(defaults)
        try changed.export(.currentLibrary, to: backup)
        try changed.combineLibraries(afterExportTo: backup)
        let all = open(defaults).games
        XCTAssertEqual(all.map(\.id).sorted(), ["a", "b", "c", "d"])
        for game in versioned { XCTAssertTrue(all.contains(game)) }
        // The known version wins in either order.
        XCTAssertEqual(GameStorage.union(plain, versioned), versioned)
    }

    @MainActor
    func testConflictsFromTwoMacsShareIdentityOnlyWhenContentsMatch() async {
        let local = game("b")
        let changed = game("b", pgn: "1. d4 *")
        let first = GameStorage.union([local], [changed])
        let second = GameStorage.union([local], [changed])
        XCTAssertNotEqual(first.last?.id, second.last?.id)
        XCTAssertEqual(GameStorage.union(first, second), first)
        let different = GameStorage.union([local], [game("b", pgn: "1. c4 *")])
        XCTAssertEqual(GameStorage.union(first, different).count, 3)
        XCTAssertEqual(GameStorage.union(first, [game("other", pgn: changed.pgn)]).count, 3)
    }

    @MainActor
    func testRetryAfterFailedRestoreToEmptyMacDoesNotResurrectDeletedGame() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        _ = try migrate(defaults)
        let (source, games) = open(defaults)
        XCTAssertTrue(source.write(try source.encodeLibrary(games.filter { $0.id != "a" }), to: .currentLibrary))
        try source.export(.currentLibrary, to: backup)
        wipe(defaults)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: support.path)
        XCTAssertThrowsError(try open(defaults).storage.restoreLibrary(from: backup))
        XCTAssertNil(defaults.object(forKey: "archivedGames.v1"))
        XCTAssertNil(defaults.object(forKey: "archivedGames.v2"))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
        try open(defaults).storage.restoreLibrary(from: backup)
        XCTAssertEqual(open(defaults).games.map(\.id).sorted(), ["b", "c"])
        XCTAssertNotNil(defaults.data(forKey: "archivedGames.v1"))
    }

    @MainActor
    func testRollbackDoesNotInstallMissingLegacyBeforeRecoveryCleanup() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let (_, v2) = try migrate(defaults)
        defaults.removeObject(forKey: "archivedGames.v1")
        let (storage, _) = open(defaults)
        try storage.export(.currentLibrary, to: backup)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: support.path)
        XCTAssertThrowsError(try storage.rollbackLibrary(afterExportTo: backup))
        XCTAssertNil(defaults.object(forKey: "archivedGames.v1"))
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), v2)
        XCTAssertEqual(try Data(contentsOf: file), v2)
    }

    @MainActor
    func testRestoreAfterRollbackKeepsTheGameThatReturned() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        _ = try migrate(defaults)
        let (storage, games) = open(defaults)
        let kept = games.filter { $0.id != "a" }
        XCTAssertTrue(storage.write(try storage.encodeLibrary(kept), to: .currentLibrary))
        try storage.export(.currentLibrary, to: backup)
        try storage.rollbackLibrary(afterExportTo: backup)
        let (older, returned) = open(defaults)
        XCTAssertEqual(Set(returned.map(\.id)), ["a", "b"])
        try older.restoreLibrary(from: backup)
        XCTAssertEqual(open(defaults).games.map(\.id).sorted(), ["a", "b", "c"])
    }

    @MainActor
    func testUnusableRecoveryLocationStillExportsDamagedGame() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defaults.set(Data("{".utf8), forKey: "savedCurrentGame")
        let (storage, _) = open(defaults)
        XCTAssertNil(storage.read(.active) { _ in nil as Int? })
        XCTAssertNotNil(storage.recoveryError)
        XCTAssertEqual(storage.warning?.exports, [.active])
        XCTAssertEqual(storage.warning?.recoveryLocation, file)
        try storage.export(.active, to: backup)
        try storage.resetAfterExport(.active, url: backup)

        let (reopened, _) = open(defaults)
        XCTAssertFalse(reopened.canSave())
        reopened.continueWithoutRecovery()
        XCTAssertTrue(reopened.write(try reopened.encodeLibrary([game("a")]), to: .currentLibrary))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}
#endif
