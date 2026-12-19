import Foundation
import Observation

/// Keep unreadable values in place, including across relaunches. All mutations
/// (even removals) go through the same check against the last validated bytes.
@MainActor @Observable
final class GameStorage {
    enum Slot: String, CaseIterable {
        case library = "archivedGames.v1"
        case active = "savedCurrentGame"
        case interrupted = "interruptedMatch.v1"
    }

    private let defaults: UserDefaults
    private var expected: [Slot: Data] = [:]
    private(set) var blocked: Set<Slot> = []
    private(set) var needsRestart = false

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        for slot in Slot.allCases {
            if let value = defaults.object(forKey: slot.rawValue) {
                guard let data = value as? Data else {
                    blocked.insert(slot)
                    continue
                }
                expected[slot] = data
            }
        }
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
        guard blocked.isEmpty, !needsRestart else { return false }
        for slot in Slot.allCases {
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
        guard canSave() else { return false }
        defaults.set(data, forKey: slot.rawValue)
        expected[slot] = data
        return canSave()
    }

    /// Export the exact bytes, even for a truncated or future format.
    func export(_ slot: Slot, to url: URL) throws {
        guard let value = defaults.object(forKey: slot.rawValue) else { throw CocoaError(.fileNoSuchFile) }
        let bytes = try (value as? Data) ?? PropertyListSerialization.data(
            fromPropertyList: value, format: .binary, options: 0)
        try bytes.write(to: url, options: .atomic)
        guard try Data(contentsOf: url) == bytes else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Only after explicit confirmation. Keep autosave disabled until a fresh
    /// model has loaded the remaining slots. Never reset a changed value.
    func resetAfterExport(_ slot: Slot, url: URL) throws {
        guard blocked.contains(slot), let current = defaults.data(forKey: slot.rawValue),
              current == expected[slot], try Data(contentsOf: url) == current else {
            throw CocoaError(.fileReadCorruptFile)
        }
        needsRestart = true
        defaults.removeObject(forKey: slot.rawValue)
        blocked.remove(slot)
    }
}
