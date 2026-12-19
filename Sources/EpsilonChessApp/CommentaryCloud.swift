#if os(macOS)
import Foundation

/// Session-only credentials. No redirects (including for custom API headers),
/// persistent caches, cookies, logs or underlying error text in the UI.
private final class CommentaryTransport: NSObject, URLSessionTaskDelegate {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config, delegate: CommentaryTransport(), delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

struct CommentaryCloud {
    typealias Send = @MainActor (URLRequest) async throws -> Data
    private let openAI: String
    private let eleven: String
    private let model: String
    private let voice: String
    private let send: Send

    init?(openAI: String, eleven: String, model: String, voice: String, licensed: Bool,
          send: @escaping Send = CommentaryTransport.send) {
        guard licensed, voice.range(of: "^[a-zA-Z0-9]{20}$", options: .regularExpression) != nil,
              voice.utf8.count == 20,
              [openAI, eleven, model].allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (33...126).contains($0) } })
        else { return nil }
        self.openAI = openAI
        self.eleven = eleven
        self.model = model
        self.voice = voice
        self.send = send
    }

    private struct Voice: Decodable {
        let voice_id: String
        let category: String
    }

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
        }
        let choices: [Choice]
    }

    // Serialize the decision to begin each request with mode changes and review.
    // A transport can return data even after cancellation.
    @MainActor
    private func request(_ request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        let data = try await send(request)
        try Task.checkCancellation()
        return data
    }

    func render(_ script: CommentaryScript) async throws -> (String, Data) {
        // Fail closed on unknown, user-cloned or third-party voices.
        var verify = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/voices/\(voice)")!)
        verify.setValue(eleven, forHTTPHeaderField: "xi-api-key")
        let info = try JSONDecoder().decode(Voice.self, from: await request(verify))
        guard info.voice_id == voice, info.category == "premade" else { throw URLError(.noPermissionsToReadFile) }

        let options = script.choices.enumerated().map { "\($0.offset) \($0.element)" }.joined(separator: "\n")
        var edit = URLRequest(url: URL(string: "https://api.openai.com/v1/chat/completions")!)
        edit.httpMethod = "POST"
        edit.setValue("Bearer " + openAI, forHTTPHeaderField: "Authorization")
        edit.setValue("application/json", forHTTPHeaderField: "Content-Type")
        edit.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "store": false, "max_completion_tokens": 16,
            "messages": [
                ["role": "system", "content": """
                 Direct an original energetic AI chess broadcast. Never imitate a person.
                 Pick the clearest script for this move. Favor concise play-by-play for routine moves,
                 build suspense for tactics and give checks a punchy finish. Return only its digit.
                 """],
                ["role": "user", "content": options]
            ]
        ])
        let result = try JSONDecoder().decode(Completion.self, from: await request(edit))
        guard let answer = result.choices.first?.message.content.trimmingCharacters(in: .whitespacesAndNewlines),
              let index = script.choices.indices.first(where: { String($0) == answer })
        else { throw URLError(.cannotParseResponse) }
        let line = script.choices[index]

        var speech = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voice)")!)
        speech.httpMethod = "POST"
        speech.setValue(eleven, forHTTPHeaderField: "xi-api-key")
        speech.setValue("application/json", forHTTPHeaderField: "Content-Type")
        speech.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        speech.httpBody = try JSONSerialization.data(withJSONObject: ["text": line, "model_id": "eleven_multilingual_v2",
            "voice_settings": ["stability": script.priority >= 3 ? 0.35 : 0.55,
                               "style": script.priority >= 3 ? 0.55 : 0.2, "similarity_boost": 0.7]])
        return (line, try await request(speech))
    }
}
#endif
