#if os(macOS)
import XCTest
@testable import EpsilonChessApp

final class LibraryMigrationTests: XCTestCase {
    @MainActor
    func testMigrationRetentionEventIdentityAndRollback() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let games = (0..<402).map { index in
            ArchivedGame(
                id: "legacy-\(index)", playedAt: .distantPast,
                result: "1-0", timeControl: nil,
                pgn: "[Event \"Seed \(index)\"]\n\n1.e4 1-0", engineMatch: index >= 201)
        }
        let legacy = try JSONEncoder().encode(games)
        defaults.set(legacy, forKey: "archivedGames.v1")
        let events = [("Open", "2024.01.01"), ("Open", "2024.01.02"), ("Cup", "2024.01.02")]
        for _ in 0..<2 {
            let model = GameModel(competitive: false, defaults: defaults)
            for (event, date) in events {
                let pgn = "[Event \"\(event)\"]\n[Date \"\(date)\"]\n\n1.e4 1-0"
                try model.importPGN(read: { pgn }, confirm: { true })
            }
        }
        let reopened = GameModel(competitive: false, defaults: defaults)
        XCTAssertEqual(reopened.archivedGames.count, 405)
        XCTAssertEqual(reopened.archivedGames.filter(\.isMatch).count, 201)
        let byID = Dictionary(uniqueKeysWithValues: reopened.archivedGames.map { ($0.id, $0.pgn) })
        for game in games { XCTAssertEqual(byID[game.id], game.pgn) }
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), legacy)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let backup = try XCTUnwrap(defaults.data(forKey: "archivedGames.v2"))
        XCTAssertThrowsError(try reopened.storage.rollbackLibrary(afterExportTo: url))
        try reopened.storage.export(.currentLibrary, to: url)
        try reopened.storage.rollbackLibrary(afterExportTo: url)
        XCTAssertEqual(try Data(contentsOf: url), backup)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), legacy)
        XCTAssertNil(defaults.object(forKey: "archivedGames.v2"))
        XCTAssertEqual(GameStorage(defaults).loadLibrary().count, 402)
        try GameStorage(defaults).restoreLibrary(from: url)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), backup)
        // Restoring over an existing library only adds missing games.
        try GameStorage(defaults).restoreLibrary(from: url)
        XCTAssertEqual(GameStorage(defaults).loadLibrary().count, 405)
        let merged = try XCTUnwrap(defaults.data(forKey: "archivedGames.v2"))
        // Re-encoding a union may change order. Check every field and the
        // exact embedded legacy copy independently of JSON ordering.
        struct Backup: Decodable {
            let legacy: Data
            let games: [ArchivedGame]
        }
        let decoded = try JSONDecoder().decode(Backup.self, from: merged)
        XCTAssertEqual(decoded.legacy, legacy)
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: decoded.games.map { ($0.id, $0) }),
            Dictionary(uniqueKeysWithValues: reopened.archivedGames.map { ($0.id, $0) }))
        defaults.set(Data("[]".utf8), forKey: "archivedGames.v1")
        let conflict = GameModel(competitive: false, defaults: defaults)
        XCTAssertTrue(conflict.storage.legacyChanged)
        XCTAssertEqual(conflict.archivedGames.count, 405)
        conflict.deleteArchivedGame(id: "legacy-0")
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), merged)
    }

    @MainActor
    func testFutureOrInterruptedMigrationDoesNotFallBackToLegacyForWrites() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = Data("[]".utf8)
        defaults.set(legacy, forKey: "archivedGames.v1")
        for input in ["{", #"{"version":3,"legacy":"W10=","games":[]}"#] {
            let bytes = Data(input.utf8)
            defaults.set(bytes, forKey: "archivedGames.v2")
            let model = GameModel(competitive: false, defaults: defaults)
            try model.importPGN(read: { "1.e4 1-0" }, confirm: { true })
            XCTAssertTrue(model.storage.blocked.contains(.currentLibrary))
            XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), bytes)
            XCTAssertEqual(defaults.data(forKey: "archivedGames.v1"), legacy)
        }
    }
}
#endif
