#if os(macOS)
import CryptoKit
import Darwin
import SwiftUI

enum Stockfish {
    static let download = URL(
        string:
            "https://github.com/official-stockfish/Stockfish/releases/download/sf_19/stockfish-macos-universal.tar.gz")!
    static let archiveHash = "a1f0e3bcc5a6927a11fe6fc8e54a779754645f3c2bae2cf13420fd1957adaa77"
    static let binaryHash = "8eed61129d1493c5d1f2fd9323f0c54c47ac49319911fbde18c6b9c87e8b13c5"
    static let directory = URL.applicationSupportDirectory.appending(path: "Epsilon Chess/Engines")
    static let managed = ManagedStockfish(directory: directory, hash: binaryHash)
    static let binary = managed.file

    static func verify(_ file: URL, hash: String) throws {
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
            SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
                .map({ String(format: "%02x", $0) }).joined() == hash
        else {
            throw EngineCheckError(message: "Stockfish checksum mismatch. The file will not be run.")
        }
    }

    static func checkManaged(_ file: URL) throws {
        try managed.checkManaged(file)
    }

    static func install(_ archive: URL, into root: URL = directory) throws -> URL {
        try verify(archive, hash: archiveHash)
        try Task.checkCancellation()
        let target = ManagedStockfish(directory: root, hash: binaryHash)
        try target.install { output in
            // tar emits a single named member and never creates archive paths.
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-xOzf", archive.path, "stockfish/stockfish-macos-universal"]
            tar.standardOutput = output
            try tar.run()
            tar.waitUntilExit()
            guard tar.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        }
        return target.file
    }

    static func existing(_ selected: String, installed: Bool) -> String? {
        ((installed ? [binary.path] : []) + [selected, "/opt/homebrew/bin/stockfish", "/usr/local/bin/stockfish"]).first
        {
            (installed || $0 != binary.path)
                && URL(fileURLWithPath: $0).lastPathComponent.lowercased().contains("stockfish")
                && EngineFile.problem($0) == nil
        }
    }
}

private final class FishProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let update: @Sendable (Double) -> Void
    init(_ update: @escaping @Sendable (Double) -> Void) { self.update = update }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    }
    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytes: Int64,
        totalBytesWritten total: Int64, totalBytesExpectedToWrite expected: Int64
    ) {
        if total > 82323876 { downloadTask.cancel() }
        update(min(1, Double(total) / 82323876))
    }
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}

struct StockfishInstall: View {
    @Binding var path: String
    @State private var job: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var errorText: String?
    @State private var state = ManagedStockfish.State.checking

    var body: some View {
        Section("Stockfish 19 · Intel and Apple silicon") {
            if let job {
                ProgressView(progress == 1 ? "Checking Stockfish…" : "Downloading Stockfish…", value: progress)
                Button("Cancel") { job.cancel() }
            } else {
                if let found = Stockfish.existing(path, installed: state == .installed) {
                    Text(found).textSelection(.enabled).truncationMode(.middle).lineLimit(1).help(found)
                    Button(path == found ? "Selected" : "Use Stockfish") { path = found }.disabled(path == found)
                }
                switch state {
                case .checking: Text("Checking installation…")
                case .blocked(let message): Text(message).foregroundStyle(.red)
                case .installed:
                    Button("Uninstall Stockfish 19", role: .destructive) {
                        do {
                            try Stockfish.managed.uninstall()
                            if path == Stockfish.binary.path { path = "" }
                            state = .missing
                            errorText = nil
                        } catch { errorText = error.localizedDescription }
                    }
                case .missing:
                    Button(errorText == nil ? "Install Stockfish 19 (82 MB)" : "Retry installation") { install() }
                }
            }
            if let errorText { Text(errorText).foregroundStyle(.red) }
            HStack {
                Link(
                    "GPLv3 licence",
                    destination: URL(string: "https://github.com/official-stockfish/Stockfish/blob/sf_19/Copying.txt")!)
                Link(
                    "Stockfish source",
                    destination: URL(string: "https://github.com/official-stockfish/Stockfish/tree/sf_19")!)
            }
            Text(
                "Runs as a separate program. Installing selects the external path and leaves your playing engine unchanged."
            ).font(.caption)
        }
        .task {
            state = await Task.detached { Stockfish.managed.state() }.value
        }
        .onDisappear { job?.cancel() }
    }

    private func install() {
        errorText = nil
        progress = 0
        job = Task {
            defer { job = nil }
            do {
                let delegate = FishProgress { value in Task { @MainActor in progress = value } }
                let (archive, response) = try await URLSession.shared.download(
                    from: Stockfish.download, delegate: delegate)
                defer { _ = unlink(archive.path) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let work = Task.detached { try Stockfish.install(archive) }
                let file = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: {
                    work.cancel()
                }
                state = .installed
                path = file.path
            } catch {
                if !Task.isCancelled { errorText = error.localizedDescription }
            }
        }
    }
}
#endif
