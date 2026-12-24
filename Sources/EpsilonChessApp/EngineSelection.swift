import ChessCore
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
import Darwin
#endif

extension GameModel {
    /// The match to offer when the sheet opens, with White listed first.
    /// A side that has no usable engine of its own gets the one chosen in Settings.
    var engineMatchDraft: EngineMatchSettings {
        var draft = preferredEngineMatchSettings
        draft.eloLimit = AppSettings.shared.eloLimit
        if !draft.firstEngineStartsWhite {
            swap(&draft.firstEngine, &draft.secondEngine)
            draft.firstEngineStartsWhite = true
        }
        #if os(macOS)
        let chosen = AppSettings.shared.externalEnginePath
        if EngineFile.problem(chosen) == nil {
            if EngineFile.problem(draft.firstEngine.executablePath) != nil { draft.firstEngine.use(chosen) }
            if EngineFile.problem(draft.secondEngine.executablePath) != nil { draft.secondEngine.use(chosen) }
        }
        #endif
        return draft
    }
}

extension EngineMatchSide {
    mutating func use(_ path: String) {
        guard path != executablePath else { return }
        executablePath = path
        reportedName = nil
    }
}

#if os(macOS)
enum EngineFile {
    /// Why this file cannot be launched, or nil. Does not run it.
    static func problem(_ path: String) -> String? {
        guard !path.isEmpty else { return "No engine chosen. Click Choose and select one." }
        let name = URL(fileURLWithPath: path).lastPathComponent
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return "\(name) is no longer at this location. Choose it again."
        }
        // Folders and app bundles also count as executable.
        guard !isDirectory.boolValue else { return "\(name) is a folder or an app. Choose the engine program itself." }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return
                "\(name) is not a program this Mac can run. Extract the download first, then choose the engine inside."
        }
        return nil
    }

    @MainActor
    static func choose(current: String, tournamentTool: TournamentTool? = nil) -> String? {
        let panel = NSOpenPanel()
        panel.title = "Choose a Chess Engine"
        panel.message = "Choose a UCI engine you trust. Epsilon Chess starts it to check that it works."
        if let tournamentTool {
            let cli = tournamentTool == .cuteChess
            panel.title = cli ? "Choose Cute Chess CLI" : "Choose a Chess Engine"
            panel.message =
                cli ? "Select the cutechess-cli executable." : "Select a trusted UCI engine for the tournament."
        }
        panel.prompt = "Choose"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        // Homebrew's bin link survives upgrades. The versioned file behind it does not.
        panel.resolvesAliases = false
        if !current.isEmpty { panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent() }
        guard panel.runModal() == .OK else { return nil }
        return panel.url?.path
    }
}

struct EngineCheckError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

enum EngineCheck {
    /// Starts the engine, waits for it to answer `uci`, and returns the name it reports.
    static func name(path: String, timeout: TimeInterval = 8) async throws -> String {
        let cancellation = EngineCancellationToken()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Keep blocking pipe and process waits off Swift's cooperative executor.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try run(path, timeout, cancellation) })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func run(_ path: String, _ timeout: TimeInterval, _ cancellation: EngineCancellationToken) throws
        -> String
    {
        if let problem = EngineFile.problem(path) { throw EngineCheckError(message: problem) }
        try Stockfish.checkManaged(URL(fileURLWithPath: path))
        let file = URL(fileURLWithPath: path).lastPathComponent
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let buffer = UCIOutputBuffer(byteLimit: 1 << 20)
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        process.executableURL = URL(fileURLWithPath: path)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A program that quits at once must not take the app down with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { buffer.finish() } else { buffer.append(data) }
        }
        defer { output.fileHandleForReading.readabilityHandler = nil }
        do {
            try process.run()
        } catch {
            throw EngineCheckError(message: "\(file) could not be started: \(error.localizedDescription)")
        }
        cancellation.attach(process) { buffer.finish() }
        defer {
            cancellation.detach(process)
            try? input.fileHandleForWriting.close()
            if process.isRunning {
                process.terminate()
                if exited.wait(timeout: .now() + .milliseconds(250)) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }

        try? input.fileHandleForWriting.write(contentsOf: Data("uci\n".utf8))
        let deadline = Date().addingTimeInterval(timeout)
        var name = file
        while !cancellation.isCancelled, Date() < deadline,
            let line = buffer.nextLine(timeout: max(0, deadline.timeIntervalSinceNow))
        {
            if line.hasPrefix("id name ") {
                let reported = line.dropFirst(8).trimmingCharacters(in: .whitespaces)
                if !reported.isEmpty { name = String(reported.prefix(80)) }
            }
            if line.trimmingCharacters(in: .whitespaces) == "uciok" {
                try? input.fileHandleForWriting.write(contentsOf: Data("quit\n".utf8))
                _ = exited.wait(timeout: .now() + .milliseconds(250))
                return name
            }
        }
        if cancellation.isCancelled { throw CancellationError() }
        guard exited.wait(timeout: .now() + .milliseconds(100)) == .success else {
            throw EngineCheckError(message: "\(file) did not answer as a UCI chess engine.")
        }
        // Gatekeeper ends a blocked program with a kill signal.
        if process.terminationReason == .uncaughtSignal, process.terminationStatus == SIGKILL {
            throw EngineCheckError(
                message:
                    "macOS stopped \(file). If you trust it, allow it in System Settings > Privacy & Security, then choose it again."
            )
        }
        throw EngineCheckError(message: "\(file) closed without answering as a UCI chess engine.")
    }
}

@MainActor
@Observable
final class EngineProbe {
    enum Status { case idle, checking, ready(path: String, name: String), failed(String) }
    private(set) var status = Status.idle

    func canAssign(_ path: String) -> Bool {
        guard case .ready(let checked, _) = status else { return false }
        return checked == path && EngineFile.problem(path) == nil
    }

    func check(_ path: String) async {
        guard !path.isEmpty else { status = .idle; return }
        status = .checking
        do {
            let name = try await EngineCheck.name(path: path)
            if !Task.isCancelled { status = .ready(path: path, name: name) }
        } catch {
            if !Task.isCancelled { status = .failed(error.localizedDescription) }
        }
    }
}

/// Shows the chosen engine's name, path and whether it works, with a native file picker.
struct EngineFileRow: View {
    let title: String
    @Binding var path: String
    @State var probe = EngineProbe()

    var body: some View {
        LabeledContent {
            Button("Choose…") {
                if let chosen = EngineFile.choose(current: path) { path = chosen }
            }
            .accessibilityLabel("Choose \(title)")
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                if !path.isEmpty {
                    Text(path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(path)
                }
                switch probe.status {
                case .idle: EmptyView()
                case .checking:
                    Text("Checking…").font(.callout).foregroundStyle(.secondary)
                case .ready:
                    Label("Ready", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.secondary)
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: path) { await probe.check(path) }
    }

    private var name: String {
        if case .ready(let checked, let name) = probe.status, checked == path { return name }
        return path.isEmpty ? "No engine chosen" : URL(fileURLWithPath: path).lastPathComponent
    }
}
#endif
