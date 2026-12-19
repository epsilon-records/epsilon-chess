#if os(macOS)
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

@MainActor protocol GMProvider {
    func stream(_ prompt: String, emit: (String) -> Void) async throws
}

struct GMDevice: GMProvider {
    static var available: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    func stream(_ prompt: String, emit: (String) -> Void) async throws {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), Self.available {
            let session = LanguageModelSession(instructions: GMFacts.instructions)
            var previous = ""
            for try await snapshot in session.streamResponse(to: prompt) {
                try Task.checkCancellation()
                guard snapshot.content.hasPrefix(previous) else { throw URLError(.cannotParseResponse) }
                emit(String(snapshot.content.dropFirst(previous.count)))
                previous = snapshot.content
            }
            return
        }
        #endif
        throw URLError(.unsupportedURL)
    }
}

enum GMSource: String, CaseIterable {
    case apple = "Apple"
    case ollama = "Ollama"
    case engine = "Engine only"
}

private final class GMTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Local Ollama can also proxy cloud models. Only offer installed weights and
/// require local resolution again at generation time, even if an alias changed.
struct GMOllama: GMProvider, Hashable {
    let name: String
    private init(name: String) { self.name = name }

    private struct Catalog: Decodable {
        struct Entry: Decodable {
            let name: String
            let size: Int64
            let remote_host: String?
            let remote_model: String?
            let capabilities: [String]?
        }
        let models: [Entry]
    }

    static func installed(in data: Data) throws -> [GMOllama] {
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        let names = catalog.models.filter {
            $0.remote_host == nil && $0.remote_model == nil && $0.size > 0 &&
            !$0.name.lowercased().contains("cloud") &&
            $0.name.range(of: #"^[a-zA-Z0-9._/-]+:[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil &&
            ($0.capabilities?.contains("completion") ?? true)
        }.map(\.name)
        return Set(names).sorted().map { GMOllama(name: $0) }
    }

    private static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config, delegate: GMTransport(), delegateQueue: nil)
    }

    static func discover() async throws -> [GMOllama] {
        let session = session()
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/tags")!, timeoutInterval: 4)
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try installed(in: data)
    }

    func request(_ prompt: String) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/chat")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": name + ":local", "stream": true, "options": ["num_predict": 768],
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
        let session = Self.session()
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request(prompt))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        for try await line in bytes.lines where !line.isEmpty {
            try Task.checkCancellation()
            let chunk = try Chunk.parse(line)
            if let text = chunk.message?.content { emit(text) }
            if chunk.done { return }
        }
        throw URLError(.networkConnectionLost)
    }
}
#endif
