#if os(macOS)
import Foundation
@MainActor protocol GMProvider {
    var name: String { get }
    func stream(_ prompt: String, emit: (String) -> Void) async throws
}

private final class GMTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Local Ollama can also proxy cloud models. Only consider installed weights and
/// require local resolution again at generation time, even if an alias changed.
struct GMOllama: GMProvider, Hashable {
    let name: String
    private init(name: String) { self.name = name }

    private struct Catalog: Decodable {
        struct Entry: Decodable {
            let name: String
            let model: String?
            let size: Int64
            let remote_host: String?
            let remote_model: String?
            let capabilities: [String]?
        }
        let models: [Entry]
    }

    private struct Details: Decodable {
        struct Metadata: Decodable {
            let family: String
            let parameter_size: String
        }
        let details: Metadata
        let capabilities: [String]
        let remote_host: String?
        let remote_model: String?
    }

    private static func session(pulling: Bool = false) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = pulling ? 6 * 3600 : 120
        return URLSession(configuration: config, delegate: GMTransport(), delegateQueue: nil)
    }

    static func select(_ tier: GMTier, in data: Data, show: (URLRequest) async throws -> Data) async throws -> GMOllama? {
        let entries = try JSONDecoder().decode(Catalog.self, from: data).models.filter {
            $0.name.lowercased() == tier.name || $0.model?.lowercased() == tier.name
        }
        guard let entry = entries.first else { return nil }
        guard entries.count == 1, entry.name == tier.name, (entry.model ?? entry.name) == tier.name,
              entry.remote_host == nil, entry.remote_model == nil,
              entry.size > 0, entry.size <= Int64(tier.downloadGB) * 1_000_000_000,
              entry.capabilities?.contains("completion") != false else { throw GMSetupError.conflict }
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/show")!, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["model": tier.local])
        let response = try await show(request)
        try Task.checkCancellation()
        let info = try JSONDecoder().decode(Details.self, from: response)
        let size = info.details.parameter_size
        guard info.remote_host == nil, info.remote_model == nil, info.capabilities.contains("completion"),
              ["qwen35", "qwen3_5"].contains(info.details.family), size.hasSuffix("B"),
              Double(size.dropLast())?.rounded() == Double(tier.rawValue) else { throw GMSetupError.conflict }
        return GMOllama(name: tier.name)
    }

    static func availability(_ tier: GMTier) async throws -> GMSetupService.Availability {
        let session = session()
        defer { session.invalidateAndCancel() }
        func load(_ request: URLRequest) async throws -> Data {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GMSetupError.server }
            return data
        }
        let request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/tags")!, timeoutInterval: 4)
        let catalog: Data
        do { catalog = try await load(request) }
        catch URLError.cannotConnectToHost { return .stopped }
        let selected = try await select(tier, in: catalog, show: load)
        return selected == nil ? .missing : .ready
    }

    static func discover(startIfNeeded: Bool) async throws -> GMOllama? {
        guard let tier = GMTier.device, GMTier.normalPressure else { return nil }
        if startIfNeeded {
            try await GMSetupService().run(tier, allowDownloads: false) { _ in }
        } else {
            guard try await availability(tier) == .ready else { return nil }
        }
        try Task.checkCancellation()
        guard GMTier.normalPressure else { return nil }
        return GMOllama(name: tier.name)
    }

    struct PullRecord: Decodable {
        let status: String?
        let error: String?
        let total: Int64?
        let completed: Int64?

        static func parse(_ line: String) throws -> GMProgress? {
            let record = try JSONDecoder().decode(Self.self, from: Data(line.utf8))
            guard record.error == nil, let status = record.status, !status.isEmpty else { throw GMSetupError.pull }
            if status == "success" { return nil }
            if let total = record.total, total > 0 {
                let done = record.completed ?? 0
                guard (0...total).contains(done) else { throw GMSetupError.pull }
                return GMProgress(label: "Downloading model layer…", fraction: Double(done) / Double(total))
            }
            return GMProgress(label: "Preparing and verifying model…")
        }
    }

    static func pullRequest(_ tier: GMTier) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/pull")!, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": tier.local, "stream": true])
        return request
    }

    static func pull(_ tier: GMTier, report: @escaping GMReport) async throws {
        let session = session(pulling: true)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        report(GMProgress(label: "Requesting \(tier.title)…"))
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: pullRequest(tier))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GMSetupError.pull }
        for try await line in bytes.lines where !line.isEmpty {
            try Task.checkCancellation()
            guard let update = try PullRecord.parse(line) else { return }
            report(update)
        }
        throw GMSetupError.pull
    }

    func request(_ prompt: String) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/chat")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": name + ":local", "stream": true, "think": false, "keep_alive": 0,
            "options": ["num_predict": 384, "num_ctx": 4096],
            "messages": [["role": "system", "content": GMFacts.instructions],
                         ["role": "user", "content": prompt]]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    struct Chunk: Decodable {
        struct Message: Decodable { let content: String }
        let message: Message?
        let done: Bool
        let done_reason: String?
        let error: String?

        static func parse(_ line: String) throws -> Chunk {
            let chunk = try JSONDecoder().decode(Chunk.self, from: Data(line.utf8))
            guard chunk.error == nil, !chunk.done || chunk.done_reason == nil || chunk.done_reason == "stop"
            else { throw URLError(.cannotParseResponse) }
            return chunk
        }
    }

    func stream(_ prompt: String, emit: (String) -> Void) async throws {
        guard GMTier.normalPressure else { throw GMSetupError.memory }
        let session = Self.session()
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request(prompt))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        for try await line in bytes.lines where !line.isEmpty {
            try Task.checkCancellation()
            guard GMTier.normalPressure else { throw GMSetupError.memory }
            let chunk = try Chunk.parse(line)
            if let text = chunk.message?.content { emit(text) }
            if chunk.done { return }
        }
        throw URLError(.networkConnectionLost)
    }
}
#endif
