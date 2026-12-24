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
    /// The user chose to keep saving although the recovery file is unusable.
    private(set) var savesWithoutRecovery = false
    /// The recovery file differs from preferences and holds a readable library.
    private(set) var canRestoreRecovery = false
    /// An older build changed v1 after migration. Both libraries are readable.
    private(set) var legacyChanged = false
    private var expected: [Slot: Data] = [:]
    /// Values of another type, which no version of the app writes.
    private var foreign: [Slot: Any] = [:]
    private var knownLegacy: Data?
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
                canRestoreRecovery = Self.decodeLibrary(copy) != nil
            }
        } catch {
            recoveryError = error.localizedDescription
        }
    }

    private func recoveryBytes() throws -> Data? {
        guard let recoveryURL else { return nil }
        do { return try Data(contentsOf: recoveryURL) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    // Write and verify the independent copy first. A crash before publishing
    // preferences leaves both candidates available for explicit recovery.
    private func publishRecovery(_ data: Data?) throws {
        guard let recoveryURL else { return }
        if savesWithoutRecovery {
            // Ordinary saves leave the file alone. Rollback must not leave
            // a recovery candidate that blocks saving on the next launch.
            if data == nil, try recoveryBytes() != nil { throw CocoaError(.fileWriteUnknown) }
            return
        }
        guard try recoveryBytes() == expected[.recovery] else { throw CocoaError(.fileWriteUnknown) }
        if let data {
            try FileManager.default.createDirectory(
                at: recoveryURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: recoveryURL, options: .atomic)
        } else if expected[.recovery] != nil {
            try FileManager.default.removeItem(at: recoveryURL)
        }
        guard try recoveryBytes() == data else { throw CocoaError(.fileWriteUnknown) }
        expected[.recovery] = data
    }

    func contains(_ slot: Slot) -> Bool { expected[slot] != nil }

    /// True also for a value of a type the app cannot read.
    func isStored(_ slot: Slot) -> Bool { contains(slot) || foreign[slot] != nil }

    func read<T>(_ slot: Slot, decode: (Data) -> T?) -> T? {
        guard let data = expected[slot] else { return nil }
        guard let value = decode(data) else {
            blocked.insert(slot)
            return nil
        }
        return value
    }

    func canSave() -> Bool {
        acceptsRestore && isUnchanged()
    }

    /// For menus: the flags only, without reading stored values while drawing.
    var acceptsRestore: Bool { blocked.isEmpty && !legacyChanged && canPublish }

    private var canPublish: Bool { (recoveryError == nil || savesWithoutRecovery) && !needsRestart }

    private func isUnchanged() -> Bool {
        for slot in Slot.allCases where slot != .recovery {
            let value = defaults.object(forKey: slot.rawValue)
            let original: Any? = expected[slot] ?? foreign[slot]
            if let value, let original, Self.same(value, original) { continue }
            if value != nil || original != nil {
                needsRestart = true
                return false
            }
        }
        return true
    }

    /// Nothing is moved or deleted. If the file becomes readable later and
    /// differs, the next launch offers both versions.
    func continueWithoutRecovery() {
        if recoveryError != nil { savesWithoutRecovery = true }
    }

    @discardableResult
    func write(_ data: Data?, to slot: Slot) -> Bool {
        guard slot != .recovery, canSave() else { return false }
        return publish(data, to: slot)
    }

    private func publish(_ data: Data?, to slot: Slot) -> Bool {
        if slot == .currentLibrary {
            do { try publishRecovery(data) } catch {
                recoveryError = error.localizedDescription
                return false
            }
            guard isUnchanged() else { return false }
            // Only rollback removes v2. Verify recovery cleanup before touching v1.
            if data == nil, let legacy = embeddedLegacy { restoreLegacy(legacy) }
        }
        defaults.set(data, forKey: slot.rawValue)
        expected[slot] = data
        return isUnchanged()
    }

    private func checkDestination(_ url: URL) throws {
        guard let recoveryURL else { return }
        let path = url.resolvingSymlinksInPath().path
        if path.caseInsensitiveCompare(recoveryURL.resolvingSymlinksInPath().path) == .orderedSame {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    /// A match reuses the interrupted slot. Verify the exact snapshot in
    /// the active slot before removing its only other copy.
    func preserveInterruptedGame() -> Bool {
        guard !needsRestart else { return false }
        guard !contains(.active), let snapshot = expected[.interrupted] else { return true }
        return write(snapshot, to: .active) && write(nil, to: .interrupted)
    }

    /// Export the exact bytes, even for a truncated or future format.
    func export(_ slot: Slot, to url: URL) throws {
        try checkDestination(url)
        let source: Any? = slot == .recovery ? try recoveryBytes() : defaults.object(forKey: slot.rawValue)
        guard let value = source else { throw CocoaError(.fileNoSuchFile) }
        let bytes =
            try (value as? Data)
            ?? PropertyListSerialization.data(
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
            Self.holds(try Data(contentsOf: url), current)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        needsRestart = true
        if slot == .recovery {
            try publishRecovery(nil)
        } else {
            defaults.removeObject(forKey: slot.rawValue)
        }
        expected[slot] = nil
        foreign[slot] = nil
        if slot == .recovery { canRestoreRecovery = false }
        blocked.remove(slot)
    }
}

/// What the paused banner must say and offer.
extension GameStorage {
    struct Warning: Equatable {
        var message: String
        var exports: [Slot] = []
        var recoveryLocation: URL? = nil
        var canRestoreRecovery = false
        var canCombine = false
        var canContinueWithoutRecovery = false
    }

    var warning: Warning? {
        let exports = Slot.allCases.filter(blocked.contains)
        let unsaved = " Current play is not being saved."
        if let recoveryError {
            let pending = !blocked.isEmpty || legacyChanged || needsRestart
            let message =
                savesWithoutRecovery && !pending
                ? "Saving without a recovery file until you reopen the app."
                : "Game saving paused." + unsaved
            return Warning(
                message: message + " The recovery file cannot be used: " + recoveryError,
                exports: exports, recoveryLocation: recoveryURL,
                canCombine: canCombine, canContinueWithoutRecovery: !savesWithoutRecovery)
        }
        if !blocked.isEmpty {
            return Warning(
                message: (blocked == [.recovery]
                    ? "Game saving paused. The recovery file differs from the saved library. Both are preserved."
                    : "Game saving paused. Unreadable or unsupported data is preserved.") + unsaved,
                exports: exports, canRestoreRecovery: canRestoreRecovery && !needsRestart,
                canCombine: canCombine)
        }
        if needsRestart {
            return Warning(
                message: "Game saving paused. Storage changed." + unsaved + " Save it as PGN and reopen the app.")
        }
        if legacyChanged {
            return Warning(
                message:
                    "Game saving paused. An older app version changed its own library. Both libraries are preserved."
                    + unsaved,
                canCombine: canCombine)
        }
        return nil
    }

    /// The recovery file can be newer, after an interrupted save, or older,
    /// after saving without it. Say what each copy holds before one is chosen.
    var recoveryComparison: String? {
        guard let file = expected[.recovery].flatMap(Self.decodeLibrary)?.games else { return nil }
        func summary(_ name: String, _ games: [ArchivedGame]) -> String {
            let count = games.count == 1 ? "1 game" : "\(games.count) games"
            guard let latest = games.map(\.playedAt).max() else { return "\(name): \(count)." }
            return "\(name): \(count), latest \(latest.formatted(date: .abbreviated, time: .shortened))."
        }
        func missing(_ games: [ArchivedGame], from others: [ArchivedGame]) -> Int {
            let known = Dictionary(grouping: others, by: \.originalID)
            return games.filter { game in
                known[game.originalID]?.contains(where: { $0.isSameGame(as: game) }) != true
            }.count
        }
        let stored =
            isStored(.currentLibrary)
            ? expected[.currentLibrary].flatMap(Self.decodeLibrary)?.games
            : isStored(.library) ? expected[.library].flatMap(Self.decodeGames) : []
        guard let stored else {
            return summary("Recovery file", file) + "\nCurrent library: cannot be read."
        }
        return [
            summary("Recovery file", file), summary("Current library", stored),
            "Only in the recovery file: \(missing(file, from: stored)).",
            "Only in the current library: \(missing(stored, from: file)).",
        ].joined(separator: "\n")
    }

    private func isReadable(_ slot: Slot) -> Bool { contains(slot) && !blocked.contains(slot) }

    /// The library list itself cannot be shown. A damaged v1 copy alone does not count.
    var isLibraryUnavailable: Bool {
        blocked.contains(.currentLibrary) || blocked.contains(.library) && !isReadable(.currentLibrary)
    }

    /// What resetting a slot does, given what else is still stored.
    func resetEffect(_ slot: Slot) -> String {
        let effect: String
        switch slot {
        case .library where isReadable(.currentLibrary):
            effect = "Reset removes only the copy kept for older app versions. Your current library keeps its games."
        case .library, .currentLibrary:
            if canRestoreRecovery {
                effect = "Reset removes this copy. You can then restore the library from the recovery file."
            } else if slot == .currentLibrary, isReadable(.library) {
                effect = "Reset returns to the library from before migration. Newer games stay only in the export."
            } else {
                effect = "Reset removes this copy. No other readable library is stored, so the library starts empty."
            }
        case .recovery where isReadable(.currentLibrary):
            effect =
                "Reset removes only the recovery file. The library in preferences keeps its games."
                + (recoveryComparison.map { "\n\n\($0)\n\n" } ?? "")
        case .recovery where canRestoreRecovery:
            effect =
                "This file holds the only current library. Reset removes it. To keep its games, cancel and use the recovery file instead."
        case .recovery:
            effect = "Reset removes the unreadable recovery file. There is no readable current library in preferences."
        case .active:
            effect = "Reset removes the saved unfinished game."
        case .interrupted:
            effect = "Reset removes the saved game from an interrupted match."
        }
        return effect + " Keep the export, and reopen the app after resetting."
    }
}

struct ArchivedGame: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let playedAt: Date
    let result: String
    let timeControl: String?
    let pgn: String
    var engineMatch: Bool? = nil
    var pgnVersion: Int? = nil

    /// Separates an original ID from the suffix that keeps a second record distinct.
    static let variantMarker = "|variant:"

    // Earlier match archives used UUIDs, ordinary archive IDs contain the FEN and moves.
    var isMatch: Bool { engineMatch ?? (UUID(uuidString: id) != nil) }

    var originalID: String { id.components(separatedBy: Self.variantMarker)[0] }

    /// Versions 0.2.0 and 0.2.1 drop `pgnVersion` when they rewrite a library.
    func isSameGame(as other: ArchivedGame) -> Bool {
        originalID == other.originalID && playedAt == other.playedAt && result == other.result
            && timeControl == other.timeControl && pgn == other.pgn && isMatch == other.isMatch
            && (pgnVersion == nil || other.pgnVersion == nil || pgnVersion == other.pgnVersion)
    }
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

    private static func decodeGames(_ data: Data) -> [ArchivedGame]? {
        guard let games = try? JSONDecoder().decode([ArchivedGame].self, from: data), valid(games) else { return nil }
        return games
    }

    private static func decodeLibrary(_ data: Data) -> Library? {
        guard let store = try? JSONDecoder().decode(Library.self, from: data),
            store.version == 2, valid(store.games)
        else { return nil }
        return store
    }

    /// v2 stays usable whatever happened to the v1 copy. A missing v1 is fine
    /// because v2 embeds it. A readable but different one must be combined.
    func loadLibrary() -> [ArchivedGame] {
        let legacy = read(.library, decode: Self.decodeGames)
        let current = read(.currentLibrary, decode: Self.decodeLibrary)
        legacyChanged = current != nil && legacy != nil && current?.legacy != expected[.library]
        guard !blocked.contains(.currentLibrary) else { return [] }
        return (current?.games ?? legacy ?? []).sorted { $0.playedAt > $1.playedAt }
    }

    private var embeddedLegacy: Data? {
        expected[.currentLibrary].flatMap(Self.decodeLibrary)?.legacy
    }

    func encodeLibrary(_ games: [ArchivedGame]) throws -> Data {
        // Without a v1 value, decode v2 once and remember the copy it embeds.
        let legacy = expected[.library] ?? knownLegacy ?? embeddedLegacy ?? Data()
        knownLegacy = legacy
        return try encode(games, legacy: legacy)
    }

    private func encode(_ games: [ArchivedGame], legacy: Data) throws -> Data {
        guard Self.valid(games) else { throw CocoaError(.fileWriteUnknown) }
        return try JSONEncoder().encode(Library(version: 2, legacy: legacy, games: games))
    }

    /// Every game from both lists. Only an identical record, apart from a dropped
    /// PGN version, counts as the same game. A different record under a used ID
    /// is kept under a new one.
    static func union(_ first: [ArchivedGame], _ second: [ArchivedGame]) -> [ArchivedGame] {
        var games = first
        // A conflict can acquire different UUID suffixes on two Macs. Its
        // original ID and record contents identify it across both backups.
        var families = Dictionary(grouping: games.indices) { games[$0].originalID }
        var ids = Set(games.map(\.id))
        for game in second {
            let root = game.originalID
            let family = families[root] ?? []
            if let index = family.first(where: { games[$0].isSameGame(as: game) }) {
                games[index].pgnVersion = games[index].pgnVersion ?? game.pgnVersion
                continue
            }
            var added = game
            if ids.contains(game.id) {
                added = ArchivedGame(
                    id: root + ArchivedGame.variantMarker + UUID().uuidString,
                    playedAt: game.playedAt, result: game.result, timeControl: game.timeControl,
                    pgn: game.pgn, engineMatch: game.isMatch, pgnVersion: game.pgnVersion)
            }
            families[root, default: []].append(games.count)
            ids.insert(added.id)
            games.append(added)
        }
        return games
    }

    /// Put v1 back where there is none, for older builds. Never replaces a value.
    private func restoreLegacy(_ data: Data) {
        let key = Slot.library.rawValue
        guard defaults.object(forKey: key) == nil, Self.decodeGames(data) != nil else { return }
        defaults.set(data, forKey: key)
        expected[.library] = data
    }

    var canCombine: Bool {
        legacyChanged && canPublish && blocked.isDisjoint(with: [.library, .currentLibrary, .recovery])
    }

    /// v1 stays in place and is embedded in the new v2. The previous v2,
    /// including the v1 it embeds, must already be exported.
    func combineLibraries(afterExportTo url: URL) throws {
        try checkDestination(url)
        guard canCombine, isUnchanged(),
            let current = expected[.currentLibrary], try Data(contentsOf: url) == current,
            let legacy = expected[.library],
            let store = Self.decodeLibrary(current), let older = Self.decodeGames(legacy)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = try encode(Self.union(store.games, older), legacy: legacy)
        guard publish(data, to: .currentLibrary) else { throw CocoaError(.fileWriteUnknown) }
        legacyChanged = false
        needsRestart = true
    }

    /// The recovery file can be ahead of preferences after an interrupted
    /// write. Keep both versions until the user chooses and exports the other.
    /// A differing v1 value stays untouched and is offered for combining next.
    func recoverLibrary(afterExportTo url: URL?) throws {
        guard blocked.contains(.recovery), !needsRestart, isUnchanged(),
            let data = expected[.recovery], try recoveryBytes() == data,
            let store = Self.decodeLibrary(data)
        else { throw CocoaError(.fileReadCorruptFile) }
        let key = Slot.currentLibrary.rawValue
        if let primary = defaults.object(forKey: key) {
            guard let url else { throw CocoaError(.fileReadCorruptFile) }
            try checkDestination(url)
            guard Self.holds(try Data(contentsOf: url), primary) else { throw CocoaError(.fileReadCorruptFile) }
        }
        needsRestart = true
        restoreLegacy(store.legacy)
        defaults.set(data, forKey: key)
        expected[.currentLibrary] = data
        foreign[.currentLibrary] = nil
        canRestoreRecovery = false
        blocked.subtract([.recovery, .currentLibrary])
    }

    /// Accepts a v2 backup or an exported v1 list. Games already on this Mac
    /// are always kept, so restoring only adds games.
    func restoreLibrary(from url: URL) throws {
        let data = try Data(contentsOf: url)
        let games = loadLibrary()
        let store = Self.decodeLibrary(data)
        guard canSave(), let added = store?.games ?? Self.decodeGames(data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let legacy = store?.legacy ?? data
        let emptyTarget = !contains(.currentLibrary) && !contains(.library)
        let restored: Data
        if !contains(.currentLibrary), let store, expected[.library] == store.legacy {
            // After rollback, preserve the exact backup if it already covers
            // every visible game. A deletion in v2 may have come back in v1.
            let combined = Self.union(added, games)
            restored = try combined == added ? data : encodeLibrary(combined)
        } else if !emptyTarget {
            restored = try encodeLibrary(Self.union(games, added))
        } else {
            restored = try store == nil ? encode(added, legacy: legacy) : data
        }
        guard write(restored, to: .currentLibrary) else { throw CocoaError(.fileWriteUnknown) }
        // Installing v1 early would turn a failed restore into a merge on retry.
        if emptyTarget { restoreLegacy(legacy) }
        needsRestart = true
    }

    func rollbackLibrary(afterExportTo url: URL) throws {
        try checkDestination(url)
        guard canSave(), let current = expected[.currentLibrary],
            try Data(contentsOf: url) == current
        else { throw CocoaError(.fileReadCorruptFile) }
        guard write(nil, to: .currentLibrary) else { throw CocoaError(.fileWriteUnknown) }
        needsRestart = true
    }
}
