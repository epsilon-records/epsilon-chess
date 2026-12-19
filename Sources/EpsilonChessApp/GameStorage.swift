import Foundation
import Observation

/// Keep unreadable values in place, including across relaunches. All mutations
/// (even removals) go through the same check against the last validated bytes.
@MainActor @Observable
final class GameStorage {
    enum Slot: String, CaseIterable {
        case recovery = "library-recovery.json"
        case currentLibrary = "archivedGames.v2"
        case library = "archivedGames.v1"
        case active = "savedCurrentGame"
        case interrupted = "interruptedMatch.v1"
    }

    private let defaults: UserDefaults
    private let recoveryURL: URL?
    private(set) var recoveryError: String?
    private var expected: [Slot: Data] = [:]
    /// Values of another type, which no version of the app writes.
    private var foreign: [Slot: Any] = [:]
    private(set) var blocked: Set<Slot> = []
    private(set) var needsRestart = false

    init(_ defaults: UserDefaults, recoveryURL: URL? = nil) {
        self.recoveryURL = recoveryURL
        self.defaults = defaults
        for slot in Slot.allCases where slot != .recovery {
            if let value = defaults.object(forKey: slot.rawValue) {
                guard let data = value as? Data else {
                    foreign[slot] = value
                    blocked.insert(slot)
                    continue
                }
                expected[slot] = data
            }
        }
        do {
            expected[.recovery] = try recoveryBytes()
            if let copy = expected[.recovery], copy != expected[.currentLibrary] {
                blocked.insert(.recovery)
            }
        } catch {
            recoveryError = error.localizedDescription
        }
    }

    private func recoveryBytes() throws -> Data? {
        guard let recoveryURL else { return nil }
        do { return try Data(contentsOf: recoveryURL) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    // Write and verify the independent copy first. A crash before publishing
    // preferences leaves both candidates available for explicit recovery.
    private func publishRecovery(_ data: Data?) throws {
        guard let recoveryURL else { return }
        guard try recoveryBytes() == expected[.recovery] else { throw CocoaError(.fileWriteUnknown) }
        if let data {
            try FileManager.default.createDirectory(at: recoveryURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: recoveryURL, options: .atomic)
        } else if expected[.recovery] != nil {
            try FileManager.default.removeItem(at: recoveryURL)
        }
        guard try recoveryBytes() == data else { throw CocoaError(.fileWriteUnknown) }
        expected[.recovery] = data
    }

    func contains(_ slot: Slot) -> Bool { expected[slot] != nil }

    func read<T>(_ slot: Slot, decode: (Data) -> T?) -> T? {
        guard let data = expected[slot] else { return nil }
        guard let value = decode(data) else {
            blocked.insert(slot)
            return nil
        }
        return value
    }

    func canSave() -> Bool {
        guard blocked.isEmpty, recoveryError == nil, !needsRestart else { return false }
        for slot in Slot.allCases where slot != .recovery {
            let value = defaults.object(forKey: slot.rawValue)
            if value != nil && !(value is Data) || value as? Data != expected[slot] {
                needsRestart = true
                return false
            }
        }
        return true
    }

    @discardableResult
    func write(_ data: Data?, to slot: Slot) -> Bool {
        guard slot != .recovery, canSave() else { return false }
        if slot == .currentLibrary {
            do { try publishRecovery(data) }
            catch {
                recoveryError = error.localizedDescription
                return false
            }
            guard canSave() else { return false }
        }
        defaults.set(data, forKey: slot.rawValue)
        expected[slot] = data
        return canSave()
    }

    private func checkDestination(_ url: URL) throws {
        guard let recoveryURL else { return }
        let path = url.resolvingSymlinksInPath().path
        if path.caseInsensitiveCompare(recoveryURL.resolvingSymlinksInPath().path) == .orderedSame {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    /// Export the exact bytes, even for a truncated or future format.
    func export(_ slot: Slot, to url: URL) throws {
        try checkDestination(url)
        let source: Any? = slot == .recovery ? try recoveryBytes() : defaults.object(forKey: slot.rawValue)
        guard let value = source else { throw CocoaError(.fileNoSuchFile) }
        let bytes = try (value as? Data) ?? PropertyListSerialization.data(
            fromPropertyList: value, format: .binary, options: 0)
        try bytes.write(to: url, options: .atomic)
        guard try Data(contentsOf: url) == bytes else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func same(_ left: Any, _ right: Any) -> Bool {
        NSArray(array: [left]).isEqual(to: [right])
    }

    /// Other types are exported as property lists, so compare their decoded values.
    private static func holds(_ file: Data, _ value: Any) -> Bool {
        if let data = value as? Data { return data == file }
        guard let copy = try? PropertyListSerialization.propertyList(from: file, format: nil) else { return false }
        return same(copy, value)
    }

    /// Only after explicit confirmation. Keep autosave disabled until a fresh
    /// model has loaded the remaining slots. Never reset a changed value.
    func resetAfterExport(_ slot: Slot, url: URL) throws {
        try checkDestination(url)
        let source: Any? = slot == .recovery ? try recoveryBytes() : defaults.object(forKey: slot.rawValue)
        guard blocked.contains(slot), let current = source,
              let original: Any = expected[slot] ?? foreign[slot], Self.same(current, original),
              Self.holds(try Data(contentsOf: url), current) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        needsRestart = true
        if slot == .recovery {
            try publishRecovery(nil)
        } else {
            defaults.removeObject(forKey: slot.rawValue)
        }
        blocked.remove(slot)
    }
}

struct ArchivedGame: Codable, Identifiable, Sendable {
    let id: String
    let playedAt: Date
    let result: String
    let timeControl: String?
    let pgn: String
    var engineMatch: Bool? = nil
    var pgnVersion: Int? = nil

    // Earlier match archives used UUIDs, ordinary archive IDs contain the FEN and moves.
    var isMatch: Bool { engineMatch ?? (UUID(uuidString: id) != nil) }
}

/// Migrate on the first successful mutation. Keep the legacy key intact for
/// older builds and include its exact bytes in every portable v2 backup.
private struct Library: Codable {
    let version: Int
    let legacy: Data
    let games: [ArchivedGame]
}

extension GameStorage {
    private static func valid(_ games: [ArchivedGame]) -> Bool {
        games.allSatisfy { $0.pgnVersion == nil || $0.pgnVersion == 2 }
            && Set(games.map(\.id)).count == games.count
    }

    func loadLibrary() -> [ArchivedGame] {
        let legacy = read(.library) { data -> [ArchivedGame]? in
            guard let games = try? JSONDecoder().decode([ArchivedGame].self, from: data),
                  Self.valid(games) else { return nil }
            return games
        }
        let current = read(.currentLibrary) { data -> [ArchivedGame]? in
            guard let store = try? JSONDecoder().decode(Library.self, from: data),
                  store.version == 2, store.legacy == (expected[.library] ?? Data()),
                  Self.valid(store.games) else { return nil }
            return store.games
        }
        guard !blocked.contains(.currentLibrary), !blocked.contains(.library) else { return [] }
        return (current ?? legacy ?? []).sorted { $0.playedAt > $1.playedAt }
    }

    func encodeLibrary(_ games: [ArchivedGame]) throws -> Data {
        guard Self.valid(games) else { throw CocoaError(.fileWriteUnknown) }
        return try JSONEncoder().encode(Library(version: 2, legacy: expected[.library] ?? Data(), games: games))
    }

    /// The recovery file can be ahead of preferences after an interrupted
    /// write. Keep both versions until the user chooses and exports the other.
    /// If preferences were lost entirely, also put back the embedded v1 bytes,
    /// but never replace a v1 value that exists and differs.
    func recoverLibrary(afterExportTo url: URL?) throws {
        guard blocked == [.recovery], !needsRestart,
              let data = expected[.recovery], try recoveryBytes() == data,
              let store = try? JSONDecoder().decode(Library.self, from: data),
              store.version == 2, Self.valid(store.games) else { throw CocoaError(.fileReadCorruptFile) }
        let legacyKey = Slot.library.rawValue
        let legacy = defaults.object(forKey: legacyKey)
        guard legacy == nil || legacy as? Data == store.legacy else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let key = Slot.currentLibrary.rawValue
        if let primary = defaults.object(forKey: key) {
            guard let url, let bytes = primary as? Data, bytes == expected[.currentLibrary],
                  try Data(contentsOf: url) == bytes else { throw CocoaError(.fileReadCorruptFile) }
            try checkDestination(url)
        }
        needsRestart = true
        if legacy == nil, !store.legacy.isEmpty { defaults.set(store.legacy, forKey: legacyKey) }
        defaults.set(data, forKey: key)
        blocked.remove(.recovery)
    }

    /// Only undo a rollback into the same, unchanged legacy library. Never
    /// overwrite an existing v2 store or silently merge two divergent histories.
    func restoreLibrary(from url: URL) throws {
        let data = try Data(contentsOf: url)
        guard canSave(), !contains(.currentLibrary),
              let store = try? JSONDecoder().decode(Library.self, from: data),
              store.version == 2, store.legacy == (expected[.library] ?? Data()),
              Self.valid(store.games), write(data, to: .currentLibrary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        needsRestart = true
    }

    func rollbackLibrary(afterExportTo url: URL) throws {
        try checkDestination(url)
        guard canSave(), let current = expected[.currentLibrary],
              try Data(contentsOf: url) == current, write(nil, to: .currentLibrary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        needsRestart = true
    }
}
