#if os(macOS)
import Foundation

enum TournamentTool: String, CaseIterable {
    case epsilon, opponent, cuteChess

    var key: String { "match.\(rawValue)Path" }

    static func executable(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && FileManager.default.isExecutableFile(atPath: path)
    }

    // Only manual selections belong in preferences. Resolve defaults on every
    // presentation, including after moving or replacing the app.
    func selection(defaults: UserDefaults, bundle: URL, root: URL = URL(fileURLWithPath: "/")) -> String {
        if let saved = defaults.string(forKey: key) {
            if Self.executable(saved) { return saved }
            defaults.removeObject(forKey: key)
        }
        if self == .epsilon {
            return Self.trusted("Contents/MacOS/epsilon-engine", under: bundle) ?? ""
        }
        let name = self == .opponent ? "stockfish" : "cutechess-cli"
        let formula = self == .opponent ? "stockfish" : "cutechess"
        #if arch(arm64)
        let prefixes = ["opt/homebrew", "usr/local", "opt/local", "usr"]
        #else
        let prefixes = ["usr/local", "opt/homebrew", "opt/local", "usr"]
        #endif
        for prefix in prefixes {
            let base = root.appendingPathComponent(prefix)
            for path in ["bin/\(name)", "opt/\(formula)/bin/\(name)"] {
                if let path = Self.trusted(path, under: base) { return path }
            }
        }
        if self == .cuteChess {
            for app in ["Cute Chess.app", "CuteChess.app", "cutechess.app"] {
                let applications = root.appendingPathComponent("Applications")
                if let path = Self.trusted("\(app)/Contents/MacOS/cutechess-cli", under: applications) {
                    return path
                }
            }
        }
        return ""
    }

    // Allow Homebrew links into its Cellar, never PATH, cwd or links out
    // of the installation prefix. Discovery runs no candidate processes.
    private static func trusted(_ relative: String, under base: URL) -> String? {
        let url = base.appendingPathComponent(relative)
        guard url.resolvingSymlinksInPath().path.hasPrefix(base.standardizedFileURL.path + "/"),
              executable(url.path)
        else { return nil }
        return url.path
    }
}
#endif
