#if os(macOS)
import Darwin
import Foundation

struct TournamentSelection {
    let path: String
    // Capture the original prefix at discovery. Only explicit overrides are unrestricted.
    private let boundary: String?

    init(manual path: String) {
        self.path = path
        boundary = nil
    }

    init?(_ relative: String, under root: URL, prefix: String) {
        // Foundation can spell /private/var as /var. Use realpath on both
        // sides, but never follow a link to redefine a fixed install prefix.
        guard !prefix.isEmpty, prefix != "/", let canonicalRoot = Self.canonicalPath(root.path) else { return nil }
        let directory = canonicalRoot == "/" ? "/" : canonicalRoot + "/"
        boundary = directory + prefix + "/"
        let base = root.appendingPathComponent(prefix, isDirectory: true)
        path = base.appendingPathComponent(relative, isDirectory: false).path
        guard launchPath != nil else { return nil }
    }

    private static func canonicalPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0),
            let resolved = realpath(path, nil)
        else { return nil }
        defer { free(resolved) }
        return FileManager.default.string(withFileSystemRepresentation: resolved, length: strlen(resolved))
    }

    var launchPath: String? {
        guard let target = Self.canonicalPath(path) else { return nil }
        if let boundary, !target.hasPrefix(boundary) { return nil }
        let url = URL(fileURLWithPath: target)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            FileManager.default.isExecutableFile(atPath: target)
        else { return nil }
        // Keep intentional aliases for user-selected tools. Never pass an
        // automatically discovered link to Process or the match manager.
        return boundary == nil ? path : target
    }
}

enum TournamentTool: String, CaseIterable {
    case epsilon, opponent, cuteChess

    var key: String { "match.\(rawValue)Path" }

    // Only manual selections belong in preferences. Resolve defaults on every
    // presentation, including after moving or replacing the app.
    func selection(defaults: UserDefaults, bundle: URL, root: URL = URL(fileURLWithPath: "/")) -> TournamentSelection? {
        if let saved = defaults.string(forKey: key) {
            let manual = TournamentSelection(manual: saved)
            if manual.launchPath != nil { return manual }
            defaults.removeObject(forKey: key)
        }
        if self == .epsilon {
            return TournamentSelection(
                "Contents/MacOS/epsilon-engine",
                under: bundle.deletingLastPathComponent(), prefix: bundle.lastPathComponent)
        }
        let name = self == .opponent ? "stockfish" : "cutechess-cli"
        let formula = self == .opponent ? "stockfish" : "cutechess"
        #if arch(arm64)
        let prefixes = ["opt/homebrew", "usr/local", "opt/local", "usr"]
        #else
        let prefixes = ["usr/local", "opt/homebrew", "opt/local", "usr"]
        #endif
        for prefix in prefixes {
            for path in ["bin/\(name)", "opt/\(formula)/bin/\(name)"] {
                if let selection = TournamentSelection(path, under: root, prefix: prefix) { return selection }
            }
        }
        if self == .cuteChess {
            for app in ["Cute Chess.app", "CuteChess.app", "cutechess.app"] {
                if let selection = TournamentSelection(
                    "\(app)/Contents/MacOS/cutechess-cli",
                    under: root, prefix: "Applications")
                {
                    return selection
                }
            }
        }
        return nil
    }
}
#endif
