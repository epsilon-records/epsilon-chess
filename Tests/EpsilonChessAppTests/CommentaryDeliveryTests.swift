#if os(macOS)
@testable import ChessCore
import XCTest
@testable import EpsilonChessApp

/// Let an obsolete request return valid bytes after cancellation. No provider
/// or audio device is involved, including when a test fails.
@MainActor
private final class DelayedProvider {
    let blocked = XCTestExpectation(description: "Provider request suspended")
    let stage: Int
    var requests: [String] = []
    private var resume: CheckedContinuation<Void, Never>?

    init(stage: Int) { self.stage = stage }

    func release() {
        resume?.resume()
        resume = nil
    }

    func send(_ request: URLRequest) async -> Data {
        requests.append(request.url!.path)
        if requests.count == stage {
            await withCheckedContinuation { continuation in
                resume = continuation
                blocked.fulfill()
            }
        }
        if request.httpMethod == "GET" {
            return Data(#"{"voice_id":"abcdefghijklmnopqrst","category":"premade"}"#.utf8)
        }
        if request.url?.host == "api.openai.com" {
            return Data(#"{"choices":[{"message":{"content":"1"}}]}"#.utf8)
        }
        return Data([1])
    }

    var service: CommentaryCloud {
        CommentaryCloud(openAI: "editor", eleven: "reader", model: "test",
                        voice: "abcdefghijklmnopqrst", licensed: true, send: send)!
    }
}

final class CommentaryDeliveryTests: XCTestCase {
    @MainActor
    private func begin(_ commentary: Commentary, _ provider: DelayedProvider) throws -> Task<Void, Never> {
        commentary.start(provider.service)
        commentary.advance(to: 1)
        commentary.call(before: .start, move: Move(from: 12, to: 28), speaker: .human,
                        quality: MoveQuality(label: "Blunder", loss: 280), ply: 1)
        return try XCTUnwrap(commentary.pending)
    }

    @MainActor
    func testInvalidationStopsLaterRequestsAndPlayback() async throws {
        for (stage, action) in [(1, "captions"), (2, "offline"), (1, "review"), (2, "stale"), (3, "review"),
                                (3, "captions"), (3, "rewind"), (3, "stop")] {
            let provider = DelayedProvider(stage: stage)
            let commentary = Commentary(play: { _, _ in XCTFail("Obsolete audio started") },
                                        speak: { _, _ in XCTFail("Replayed obsolete line") })
            let task = try begin(commentary, provider)
            let original = commentary.caption
            await fulfillment(of: [provider.blocked], timeout: 3)
            switch action {
            case "captions": commentary.start(speak: false)
            case "offline": commentary.start()
            case "review": commentary.review()
            case "stale": commentary.advance(to: 4)
            case "rewind": commentary.rewind(to: 0)
            default: commentary.stop()
            }
            XCTAssertTrue(task.isCancelled, action)
            XCTAssertNil(commentary.pending)
            provider.release()
            await task.value
            XCTAssertEqual(provider.requests.count, stage, action)
            XCTAssertEqual(commentary.caption, ["captions", "offline"].contains(action) ? original : "", action)
            XCTAssertFalse(commentary.status.contains("Preparing"))
        }
    }

    @MainActor
    func testMateBypassesDelayedLookupButWaitsForPlayingAudio() async throws {
        let game = try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game
        for preparing in [true, false] {
            let provider = DelayedProvider(stage: preparing ? 1 : 0)
            var voices: [CommentaryVoice] = []
            let commentary = Commentary(play: { voice, _ in voices.append(voice) })
            commentary.start(provider.service)
            commentary.advance(to: 3)
            commentary.call(before: try XCTUnwrap(game.position(atPly: 2)), move: game.moves[2],
                            speaker: .human, quality: MoveQuality(label: "Blunder", loss: 300), ply: 3)
            let first = try XCTUnwrap(commentary.pending)
            if preparing {
                await fulfillment(of: [provider.blocked], timeout: 3)
            } else {
                await first.value
                XCTAssertNil(commentary.pending)
            }
            let original = commentary.caption
            commentary.advance(to: 4)
            commentary.call(before: try XCTUnwrap(game.position(atPly: 3)), move: game.moves[3],
                            speaker: .external, quality: nil, ply: 4)
            if preparing {
                guard first.isCancelled else {
                    provider.release()
                    commentary.stop()
                    return XCTFail("Mate blocked by pending lookup")
                }
                XCTAssertNotEqual(commentary.caption, original)
            } else {
                XCTAssertEqual(commentary.caption, original)
                XCTAssertNil(commentary.pending)
                try XCTUnwrap(voices.first).done()
            }
            let mate = try XCTUnwrap(commentary.pending)
            await mate.value
            XCTAssertTrue(commentary.caption.lowercased().contains("mate"))
            provider.release()
            await first.value
            XCTAssertEqual(voices.count, preparing ? 1 : 2)
            XCTAssertEqual(provider.requests.count, preparing ? 4 : 6)
            commentary.review()
            XCTAssertTrue(commentary.caption.isEmpty)
            voices.last?.done()
            XCTAssertTrue(commentary.caption.isEmpty)
        }
    }
}
#endif
