#if os(macOS)
import AppKit
import Foundation
import SwiftUI

/// A native front end to Cute Chess CLI. The engines run in independent UCI processes.
@MainActor
@Observable
final class EngineTournamentController {
    var epsilonPath = UserDefaults.standard.string(forKey: "match.epsilonPath") ?? "" { didSet { UserDefaults.standard.set(epsilonPath, forKey: "match.epsilonPath") } }
    var opponentPath = UserDefaults.standard.string(forKey: "match.opponentPath") ?? "" { didSet { UserDefaults.standard.set(opponentPath, forKey: "match.opponentPath") } }
    var cuteChessPath = UserDefaults.standard.string(forKey: "match.cuteChessPath") ?? "/opt/homebrew/bin/cutechess-cli" { didSet { UserDefaults.standard.set(cuteChessPath, forKey: "match.cuteChessPath") } }
    var pairs = max(1, UserDefaults.standard.object(forKey: "match.pairs") as? Int ?? 10) { didSet { UserDefaults.standard.set(pairs, forKey: "match.pairs") } }
    var secondsPerGame = max(1, UserDefaults.standard.object(forKey: "match.secondsPerGame") as? Int ?? 60) { didSet { UserDefaults.standard.set(secondsPerGame, forKey: "match.secondsPerGame") } }
    var incrementSeconds = max(0, UserDefaults.standard.object(forKey: "match.incrementSeconds") as? Int ?? 1) { didSet { UserDefaults.standard.set(incrementSeconds, forKey: "match.incrementSeconds") } }
    var outputDirectory = UserDefaults.standard.string(forKey: "match.outputDirectory") ?? "" { didSet { UserDefaults.standard.set(outputDirectory, forKey: "match.outputDirectory") } }
    private(set) var log = ""
    private(set) var isRunning = false
    private(set) var error: String?
    private(set) var lastPGN: URL?
    private var process: Process?
    private var outputPipe: Pipe?

    func selectExecutable(_ target: ExecutableTarget) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Executable"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch target {
        case .epsilon: epsilonPath = url.path
        case .opponent: opponentPath = url.path
        case .cuteChess: cuteChessPath = url.path
        }
    }

    enum ExecutableTarget { case epsilon, opponent, cuteChess }

    func start() {
        guard !isRunning else { return }
        let paths = [epsilonPath, opponentPath, cuteChessPath]
        guard paths.allSatisfy({ FileManager.default.isExecutableFile(atPath: $0) }) else {
            error = "Choose executable paths for Epsilon Engine, the opponent, and cutechess-cli."
            return
        }
        guard (1...500).contains(pairs), (1...86400).contains(secondsPerGame),
              (0...3600).contains(incrementSeconds) else {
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
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            self.error = "Cannot create results directory: \(error.localizedDescription)"
            return
        }
        let file = folder.appendingPathComponent("match-\(UUID().uuidString).pgn")
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: cuteChessPath)
        p.arguments = [
            "-engine", "name=Epsilon", "cmd=\(epsilonPath)", "proto=uci",
            "-engine", "name=Opponent", "cmd=\(opponentPath)", "proto=uci",
            "-each", "tc=\(secondsPerGame)+\(incrementSeconds)",
            "-rounds", String(pairs), "-games", "2", "-repeat",
            "-concurrency", "1", "-recover", "-pgnout", file.path,
            "-ratinginterval", "1"
        ]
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
    @State private var match = EngineTournamentController()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Engine matches").font(.title2.weight(.semibold))
            Text("Run Epsilon against Stockfish or any UCI engine using Cute Chess.")
                .foregroundStyle(.secondary)
            Form {
                LabeledContent("Epsilon executable") {
                    HStack {
                        TextField("Path", text: $match.epsilonPath)
                        Button("Browse…") { match.selectExecutable(.epsilon) }
                    }
                }
                LabeledContent("Opponent executable") {
                    HStack {
                        TextField("Path", text: $match.opponentPath)
                        Button("Browse…") { match.selectExecutable(.opponent) }
                    }
                }
                LabeledContent("Cute Chess CLI") {
                    HStack {
                        TextField("Path", text: $match.cuteChessPath)
                        Button("Browse…") { match.selectExecutable(.cuteChess) }
                    }
                }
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
                }
                Button("Reveal PGN") { match.revealPGN() }
                    .disabled(match.lastPGN == nil)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(match.isRunning)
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
        .interactiveDismissDisabled(match.isRunning)
        .padding(20)
        .frame(minWidth: 620, minHeight: 620)
    }
}
#endif
