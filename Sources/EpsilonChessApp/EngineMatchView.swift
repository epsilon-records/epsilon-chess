#if os(macOS)
import AppKit
import Foundation
import Observation
import SwiftUI

/// Runs a paired-color UCI tournament using a locally installed cutechess-cli.
@MainActor
@Observable
final class EngineMatchModel {
    var epsilonPath = ""
    var opponentPath = ""
    var cuteChessPath = "/opt/homebrew/bin/cutechess-cli"
    var pairs = 10
    var baseSeconds = 60
    var incrementSeconds = 1
    var outputFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/Epsilon Chess Matches").path
    private(set) var isRunning = false
    private(set) var log = ""
    private(set) var error: String?
    private(set) var lastPGN: URL?
    private var process: Process?
    private var reader: Task<Void, Never>?

    func start() {
        guard !isRunning else { return }
        let fm = FileManager.default
        guard [epsilonPath, opponentPath, cuteChessPath].allSatisfy({ fm.isExecutableFile(atPath: $0) }) else {
            error = "Choose executable files for Epsilon Engine, the opponent, and Cute Chess CLI."
            return
        }
        guard pairs > 0, pairs <= 1000, baseSeconds > 0, incrementSeconds >= 0 else {
            error = "Choose 1–1000 game pairs, a positive base time, and a nonnegative increment."
            return
        }
        do {
            let directory = URL(fileURLWithPath: outputFolder, isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let pgn = directory.appendingPathComponent("games.pgn")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cuteChessPath)
            process.arguments = [
                "-engine", "name=Epsilon", "cmd=\(epsilonPath)", "proto=uci",
                "option.OwnBook=false",
                "-engine", "name=Opponent", "cmd=\(opponentPath)", "proto=uci",
                "-each", "tc=\(baseSeconds)+\(incrementSeconds)",
                "-rounds", String(pairs), "-games", "2", "-repeat",
                "-concurrency", "1", "-recover", "-pgnout", pgn.path,
            ]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            self.process = process
            self.lastPGN = pgn
            self.log = "Started \(pairs * 2) games. Results: \(directory.path)\n"
            self.error = nil
            self.isRunning = true
            reader = Task.detached(priority: .utility) { [weak self] in
                let handle = output.fileHandleForReading
                while !Task.isCancelled {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    let message = String(decoding: data, as: UTF8.self)
                    await MainActor.run { self?.log += message }
                }
                process.waitUntilExit()
                await MainActor.run {
                    self?.isRunning = false
                    self?.process = nil
                    if process.terminationStatus != 0 {
                        self?.error = "Tournament stopped (exit code \(process.terminationStatus))."
                    }
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stop() {
        guard let process, process.isRunning else { return }
        process.terminate()
    }

    func revealResults() {
        guard let lastPGN else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastPGN])
    }
}

struct EngineMatchView: View {
    @State private var match = EngineMatchModel()

    var body: some View {
        Form {
            Section("UCI executables") {
                fileRow("Epsilon Engine", path: $match.epsilonPath)
                fileRow("Opponent (Stockfish or any UCI engine)", path: $match.opponentPath)
                fileRow("Cute Chess CLI", path: $match.cuteChessPath)
                Text("Install Cute Chess CLI and select executable files. Matches run locally, without an account.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Match") {
                Stepper("Paired games: \(match.pairs) (\(match.pairs * 2) total)", value: $match.pairs, in: 1...1000)
                Stepper("Base time: \(match.baseSeconds) seconds", value: $match.baseSeconds, in: 1...3600)
                Stepper("Increment: \(match.incrementSeconds) seconds", value: $match.incrementSeconds, in: 0...60)
                TextField("Results directory", text: $match.outputFolder)
            }
            Section("Results") {
                HStack {
                    Button("Start Match") { match.start() }.disabled(match.isRunning)
                    Button("Stop") { match.stop() }.disabled(!match.isRunning)
                    Button("Show PGN in Finder") { match.revealResults() }.disabled(match.lastPGN == nil)
                }
                if let error = match.error { Text(error).foregroundStyle(.red) }
                ScrollView {
                    Text(match.log.isEmpty ? "No games started." : match.log)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }.frame(minHeight: 180)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 650, minHeight: 600)
        .navigationTitle("Engine Matches")
        .onDisappear { match.stop() }
    }

    private func fileRow(_ title: String, path: Binding<String>) -> some View {
        HStack {
            TextField(title, text: path)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = false
                panel.canChooseFiles = true
                if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
            }
        }
    }
}
#endif
