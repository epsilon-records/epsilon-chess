#if os(macOS)
import Foundation
import Security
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
    case automatic = "On this Mac"
    case anthropic = "Anthropic"
    case openAI = "OpenAI"

    var model: String {
        switch self {
        case .automatic: return "Apple Intelligence"
        case .anthropic: return "claude-opus-5-5"
        case .openAI: return "gpt-4.1"
        }
    }

    private func query(service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: rawValue]
    }

    func savedKey(service: String = "EpsilonChess.AskGM") -> String? {
        var request = query(service: service)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveKey(_ key: String?, service: String = "EpsilonChess.AskGM") -> Bool {
        let query = query(service: service)
        guard let key else {
            let result = SecItemDelete(query as CFDictionary)
            return result == errSecSuccess || result == errSecItemNotFound
        }
        let fields: [String: Any] = [kSecValueData as String: Data(key.utf8),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            return SecItemAdd(query.merging(fields) { _, value in value } as CFDictionary, nil) == errSecSuccess
        }
        return result == errSecSuccess
    }
}

private final class GMTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct GMCloud: GMProvider {
    let source: GMSource
    let key: String

    func request(_ prompt: String) throws -> URLRequest {
        guard source != .automatic, !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw URLError(.userAuthenticationRequired) }
        let claude = source == .anthropic
        let endpoint = claude ? "https://api.anthropic.com/v1/messages" : "https://api.openai.com/v1/responses"
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": source.model, "stream": true]
        if claude {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            body["system"] = GMFacts.instructions
            body["messages"] = [["role": "user", "content": prompt]]
            body["max_tokens"] = 768
        } else {
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            body["instructions"] = GMFacts.instructions
            body["input"] = prompt
            body["store"] = false
            body["max_output_tokens"] = 768
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func stream(_ prompt: String, emit: (String) -> Void) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 60
        let session = URLSession(configuration: config, delegate: GMTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request(prompt))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        for try await line in bytes.lines where line.hasPrefix("data:") {
            try Task.checkCancellation()
            let data = Data(line.dropFirst(5).utf8)
            guard let event = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "response.output_text.delta":
                if let text = event["delta"] as? String { emit(text) }
            case "content_block_delta":
                if let delta = event["delta"] as? [String: Any], let text = delta["text"] as? String { emit(text) }
            case "message_delta":
                if let delta = event["delta"] as? [String: Any], let stop = delta["stop_reason"] as? String,
                   stop != "end_turn" { throw URLError(.cannotParseResponse) }
            case "response.completed", "message_stop": return
            case "error", "response.failed", "response.incomplete": throw URLError(.badServerResponse)
            default: continue
            }
        }
        throw URLError(.networkConnectionLost)
    }
}
#endif
