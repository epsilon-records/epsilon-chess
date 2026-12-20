#if os(macOS)
import AppKit
import CoreServices
import CryptoKit
import Foundation

/// The URL, byte length, digest and developer identities are reviewed together.
/// Only the verified bundle's CLI runs. Never launch the updater or modify PATH.
enum GMInstaller {
    static let source = URL(string: "https://github.com/ollama/ollama/releases/download/v0.40.25/Ollama-darwin.zip")!
    static let bytes: Int64 = 238_525_777
    static let sha256 = "f5aef5fd69ab8da5d075bff558caaae58f663cc10894e7ca1f5ce854aa765c2d"
    static let cli = "Contents/Resources/ollama"
    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Epsilon Chess/Coaching", isDirectory: true)
    }

    static func existing() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [URL(fileURLWithPath: "/Applications/Ollama.app"),
                home.appendingPathComponent("Applications/Ollama.app"),
                directory.appendingPathComponent("Ollama.app")].first {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    static func allowedAsset(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "release-assets.githubusercontent.com" &&
            url.port == nil && url.user == nil && url.password == nil
    }

    static func verifyArchive(_ file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty {
            try Task.checkCancellation()
            count += Int64(block.count)
            guard count <= bytes else { throw GMSetupError.verification }
            hash.update(data: block)
        }
        guard count == bytes, hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha256
        else { throw GMSetupError.verification }
    }

    static func verify(_ app: URL, check: (String, [String]) throws -> Void = runTool) throws {
        let identity = "anchor apple generic and certificate leaf[subject.OU] = \"3MU9H2V9Y9\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        for (path, id) in [(app, "com.electron.ollama"), (app.appendingPathComponent(cli), "ai.ollama.ollama")] {
            try check("/usr/bin/codesign", ["--verify", "--strict", "--all-architectures",
                                            "-R=\(identity) and identifier \"\(id)\"", path.path])
        }
        try check("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])
    }

    private static func runTool(_ tool: String, _ arguments: [String]) throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else { throw GMSetupError.verification }
    }

    static func install(report: @escaping GMReport) async throws -> URL {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        await report(GMProgress(label: "Downloading Ollama…", fraction: 0))
        try Task.checkCancellation()
        let (file, response) = try await session.download(for: URLRequest(url: source), delegate: Download(report))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let final = response.url, final == source || allowedAsset(final) else { throw GMSetupError.verification }
        await report(GMProgress(label: "Checking Ollama’s download and signature…"))
        try verifyArchive(file)
        let fm = FileManager.default
        let stage = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        var app = stage.appendingPathComponent("Ollama.app")
        try runTool("/usr/bin/ditto", ["-x", "-k", "--qtn", file.path, stage.path])
        // URLSession downloads may lack quarantine when the host is not sandboxed.
        if try app.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties == nil {
            var values = URLResourceValues()
            values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
                                           kLSQuarantineDataURLKey as String: source]
            try app.setResourceValues(values)
        }
        try verify(app)
        try Task.checkCancellation()
        let destination = directory.appendingPathComponent("Ollama.app")
        // moveItem refuses an occupied destination, including a concurrent install.
        try fm.moveItem(at: app, to: destination)
        return destination
    }

    static func start(_ app: URL) async throws {
        try verify(app)
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = app.appendingPathComponent(cli)
        process.arguments = ["serve"]
        process.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                               "PATH": "/usr/bin:/bin", "OLLAMA_HOST": "127.0.0.1:11434",
                               "OLLAMA_NO_CLOUD": "1", "OLLAMA_NUM_PARALLEL": "1",
                               "OLLAMA_CONTEXT_LENGTH": "4096"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw GMSetupError.server }
        await GMServer.shared.adopt(process)
    }

    private final class Download: NSObject, URLSessionDownloadDelegate {
        let report: GMReport
        init(_ report: @escaping GMReport) { self.report = report }
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.map(GMInstaller.allowedAsset) == true ? request : nil)
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            guard totalBytesWritten <= GMInstaller.bytes else { downloadTask.cancel(); return }
            let fraction = Double(totalBytesWritten) / Double(GMInstaller.bytes)
            Task { @MainActor in report(GMProgress(label: "Downloading Ollama…", fraction: fraction)) }
        }
    }
}

@MainActor private final class GMServer {
    static let shared = GMServer()
    private var process: Process?
    private var observer: NSObjectProtocol?

    func adopt(_ process: Process) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        self.process = process
        observer = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak process] _ in
            if let process, process.isRunning { process.terminate() }
        }
    }
}
#endif
