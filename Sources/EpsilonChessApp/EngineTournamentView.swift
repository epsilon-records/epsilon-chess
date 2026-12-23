#if os(macOS)
import AppKit
import Foundation
import SwiftUI

/// A native front end to Cute Chess CLI. The engines run in independent UCI processes.
@MainActor
@Observable
final class EngineTournamentController {
    private var paths: [TournamentTool: TournamentSelection] = [:]
    private let defaults: UserDefaults
    private let bundle: URL
    private let root: URL
    private let managed: ManagedStockfish

    init(
        defaults: UserDefaults = .standard, bundle: URL = Bundle.main.bundleURL,
        root: URL = URL(fileURLWithPath: "/"), managed: ManagedStockfish = Stockfish.managed
    ) {
        self.managed = managed
        self.defaults = defaults
        self.bundle = bundle
        self.root = root
        for tool in TournamentTool.allCases {
            paths[tool] = tool.selection(defaults: defaults, bundle: bundle, root: root)
        }
    }

    subscript(tool: TournamentTool) -> String {
        get { paths[tool]?.path ?? "" }
        set {
            paths[tool] = TournamentSelection(manual: newValue)
            defaults.set(newValue, forKey: tool.key)
            error = nil
        }
    }

    func automatic(_ tool: TournamentTool) {
        defaults.removeObject(forKey: tool.key)
        paths[tool] = tool.selection(defaults: defaults, bundle: bundle, root: root)
        error = nil
    }

    func launchPath(_ tool: TournamentTool) -> String? {
        paths[tool]?.launchPath
    }

    var toolsReady: Bool {
        TournamentTool.allCases.allSatisfy { launchPath($0) != nil }
    }

    var settingsValid: Bool {
        (1...500).contains(pairs) && (1...86400).contains(secondsPerGame)
            && (0...3600).contains(incrementSeconds)
    }

    var pairs = max(1, UserDefaults.standard.object(forKey: "match.pairs") as? Int ?? 10) {
        didSet { UserDefaults.standard.set(pairs, forKey: "match.pairs") }
    }
    var secondsPerGame = max(1, UserDefaults.standard.object(forKey: "match.secondsPerGame") as? Int ?? 60) {
        didSet { UserDefaults.standard.set(secondsPerGame, forKey: "match.secondsPerGame") }
    }
    var incrementSeconds = max(0, UserDefaults.standard.object(forKey: "match.incrementSeconds") as? Int ?? 1) {
        didSet { UserDefaults.standard.set(incrementSeconds, forKey: "match.incrementSeconds") }
    }
    var outputDirectory = UserDefaults.standard.string(forKey: "match.outputDirectory") ?? "" {
        didSet { UserDefaults.standard.set(outputDirectory, forKey: "match.outputDirectory") }
    }
    private(set) var log = ""
    private let activity = MatchActivity()
    private(set) var isRunning = false {
        didSet { activity.setActive(isRunning) }
    }
    private(set) var error: String?
    private(set) var lastPGN: URL?
    private var process: Process?
    private var outputPipe: Pipe?

    func selectExecutable(_ target: TournamentTool) {
        if let path = EngineFile.choose(current: self[target], tournamentTool: target) { self[target] = path }
    }

    // QProcess receives each cmd= value as a literal executable path.
    // Process already preserves spaces within an argument.
    func launchConfiguration(pgn file: URL) -> (executable: URL, arguments: [String])? {
        error = nil
        guard let epsilon = launchPath(.epsilon), let opponent = launchPath(.opponent),
            let cli = launchPath(.cuteChess)
        else { return nil }
        do {
            for path in [epsilon, opponent, cli] {
                try managed.checkManaged(URL(fileURLWithPath: path))
            }
        } catch {
            self.error = error.localizedDescription
            return nil
        }
        return (
            URL(fileURLWithPath: cli),
            [
                "-engine", "name=Epsilon", "cmd=\(epsilon)", "proto=uci",
                "-engine", "name=Opponent", "cmd=\(opponent)", "proto=uci",
                "-each", "tc=\(secondsPerGame)+\(incrementSeconds)",
                "-rounds", String(pairs), "-games", "2", "-repeat",
                "-concurrency", "1", "-recover", "-pgnout", file.path,
                "-ratinginterval", "1",
            ]
        )
    }

    func start() {
        guard !isRunning else { return }
        guard settingsValid else {
            error = "Enter 1–500 pairs, 1–86400 seconds, and 0–3600 increment seconds."
            return
        }
        let folder: URL
        if outputDirectory.isEmpty {
            folder = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Documents/Epsilon Chess Matches", isDirectory: true)
        } else {
            folder = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        }
        let file = folder.appendingPathComponent("match-\(UUID().uuidString).pgn")
        guard let launch = launchConfiguration(pgn: file) else {
            error = error ?? "A match tool is missing or outside its installation. Use Auto or choose an executable."
            return
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            self.error = "Cannot create results directory: \(error.localizedDescription)"
            return
        }
        let p = Process()
        let pipe = Pipe()
        p.executableURL = launch.executable
        p.arguments = launch.arguments
        p.standardOutput = pipe
        p.standardError = pipe
        log = ""
        error = nil
        lastPGN = file
        do {
            try p.run()
        } catch {
            self.error = "Could not start match: \(error.localizedDescription)"
            return
        }
        process = p
        outputPipe = pipe
        isRunning = true
        // Blocking reads happen off the main actor; UI updates return to the main actor.
        let reader = pipe.fileHandleForReading
        Task.detached { [weak self] in
            while true {
                let data = reader.availableData
                if data.isEmpty { break }
                let chunk = String(decoding: data, as: UTF8.self)
                await MainActor.run { self?.log.append(chunk) }
            }
            p.waitUntilExit()
            let exitCode = p.terminationStatus
            await MainActor.run {
                guard let self else { return }
                self.isRunning = false
                self.process = nil
                self.outputPipe = nil
                if exitCode != 0 && self.error == nil {
                    self.error = "Match stopped (exit code \(exitCode)). See match output."
                }
            }
        }
    }

    func stop() {
        guard let process, process.isRunning else { return }
        process.terminate()
    }

    func revealPGN() {
        guard let lastPGN, FileManager.default.fileExists(atPath: lastPGN.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastPGN])
    }
}

struct EngineTournamentView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var match: EngineTournamentController

    private func toolRow(_ tool: TournamentTool, _ label: String, _ hint: String) -> some View {
        let path = match[tool]
        let valid = match.launchPath(tool) != nil
        let name = (path as NSString).lastPathComponent
        return LabeledContent(label) {
            VStack(alignment: .leading, spacing: 4) {
                Text(valid ? name : hint)
                    .help(path)
                    .font(.callout)
                    .lineLimit(2)
                if !path.isEmpty {
                    Text(path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(path)
                }
                HStack {
                    Button("Choose…") { match.selectExecutable(tool) }
                        .accessibilityLabel("Choose \(label)")
                    Button("Auto") { match.automatic(tool) }
                        .help("Clear this override and search again")
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Engine matches").font(.title2.weight(.semibold))
            Text("Run Epsilon against Stockfish or any UCI engine using Cute Chess.")
                .foregroundStyle(.secondary)
            Form {
                toolRow(.epsilon, "Epsilon", "Open the packaged app or choose an executable Epsilon UCI binary.")
                toolRow(
                    .opponent, "Opponent",
                    "Install Stockfish (brew install stockfish) or choose another UCI executable.")
                toolRow(
                    .cuteChess, "Cute Chess", "Install Cute Chess with cutechess-cli or browse to its CLI executable.")
                Stepper("Paired rounds: \(match.pairs) (\(match.pairs * 2) games)", value: $match.pairs, in: 1...500)
                Stepper("Seconds per game: \(match.secondsPerGame)", value: $match.secondsPerGame, in: 1...86400)
                Stepper("Increment: \(match.incrementSeconds) seconds", value: $match.incrementSeconds, in: 0...3600)
                TextField("Results folder (optional)", text: $match.outputDirectory)
            }
            .disabled(match.isRunning)
            HStack {
                if match.isRunning {
                    ProgressView().controlSize(.small)
                    Button("Stop match", role: .destructive) { match.stop() }
                } else {
                    Button("Start match") { match.start() }.buttonStyle(.borderedProminent)
                        .disabled(!match.toolsReady || !match.settingsValid)
                }
                Button("Reveal PGN") { match.revealPGN() }
                    .disabled(match.lastPGN == nil)
                Spacer()
                Button(match.isRunning ? "Run in Background" : "Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            if let error = match.error {
                Text(error).foregroundStyle(.red)
            }
            ScrollView {
                Text(match.log.isEmpty ? "Match output will appear here." : match.log)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 180)
            .padding(8)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 620)
    }
}
#endif
