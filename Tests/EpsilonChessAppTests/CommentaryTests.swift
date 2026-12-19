#if os(macOS)
@testable import ChessCore
import XCTest
@testable import EpsilonChessApp

final class CommentaryTests: XCTestCase {
    private let voice = "abcdefghijklmnopqrst"
    private let move = Move(from: 12, to: 28)

    private func cloud(_ send: @escaping CommentaryCloud.Send) throws -> CommentaryCloud {
        try XCTUnwrap(CommentaryCloud(openAI: "editor", eleven: "reader", model: "test-model",
                                      voice: voice, licensed: true, send: send))
    }

    private func script() throws -> CommentaryScript {
        let book = Decision(move: move, san: "e4", source: .book, summary: "PRIVATE",
                            notes: [], line: "PRIVATE", evaluation: "PRIVATE")
        return try XCTUnwrap(CommentaryScript(before: .start, move: move, speaker: .epsilon(book)))
    }

    func testRecordedScoreDoesNotPromiseAnUnfinishedComparison() throws {
        let note = StepNote(step: .verification, text: "Searched 4 plies.", decisive: false)
        let decision = Decision(move: move, san: "e4", source: .quiet, summary: "e4",
                                notes: [note], line: "e4 e5", evaluation: "+0.1")
        var game = GameRecord()
        XCTAssertTrue(game.play(move))
        let explanation = RecordedChoice(decision: decision, before: .start, after: game.current).explanation(for: .white)
        XCTAssertTrue(explanation.contains("+0.1"))
        XCTAssertFalse(explanation.contains("records the actual comparison"))
    }

    func testNeuralMoveOnlyDescribesBoardFactsEvenWithStrayProcedureNote() throws {
        let stray = StepNote(step: .fork, text: "PRIVATE", decisive: true)
        let decision = Decision(move: move, san: "e4", source: .neural, summary: "PRIVATE",
                                notes: [stray], line: "PRIVATE", evaluation: "PRIVATE")
        let script = try XCTUnwrap(CommentaryScript(before: .start, move: move, speaker: .epsilon(decision)))
        let call = "Epsilon Neural moves White's pawn from e2 to e4!"
        XCTAssertEqual(script.choices, [call, "Eyes on e4! " + call, "And here we go! " + call])
    }

    func testBoundToLegalMoveAndActor() throws {
        for line in try script().choices {
            XCTAssertTrue(line.contains("Epsilon"))
            XCTAssertTrue(line.contains("opening book"))
            XCTAssertFalse(line.contains("PRIVATE"))
        }
        let wrong = Decision(move: move, san: "d4", source: .fork, summary: "", notes: [], line: "", evaluation: nil)
        XCTAssertNil(CommentaryScript(before: .start, move: move, speaker: .epsilon(wrong)))
        XCTAssertNil(CommentaryScript(before: .start, move: Move(from: 12, to: 44), speaker: .human))
        for speaker in [MoveSpeaker.human, .external] {
            let call = try XCTUnwrap(CommentaryScript(before: .start, move: move, speaker: speaker))
            XCTAssertTrue(call.choices.allSatisfy { $0.contains("e2 to e4") && !$0.contains("Epsilon") })
        }
    }

    @MainActor
    func testGameCommitReviewAndFairPlay() async throws {
        let forbidden = GameModel(competitive: true, record: GameRecord(), human: .white, requestReply: { _ in })
        forbidden.commentary.start()
        forbidden.play(move)
        XCTAssertTrue(forbidden.commentary.caption.isEmpty)
        let model = GameModel(competitive: false, record: GameRecord(), human: .white, requestReply: { _ in })
        XCTAssertFalse(model.commentary.enabled)
        model.commentary.start()
        model.play(move)
        XCTAssertTrue(model.commentary.caption.contains("human player"))
        model.commentary.stop()
        XCTAssertTrue(model.commentary.caption.isEmpty)

        let game = try PGNImporter.importGame("1. e4 e5 *").game
        let review = GameModel(competitive: false, record: game)
        review.commentary.start()
        review.commentary.call(before: .start, move: move, speaker: .human)
        review.reviewMove(0)
        XCTAssertFalse(review.permitsCommentary)
        XCTAssertTrue(review.commentary.caption.isEmpty)
    }

    @MainActor
    func testSupersededVoiceLookupCannotContinue() async throws {
        let commentary = Commentary()
        let started = expectation(description: "Voice lookup")
        let service = try cloud { request in
            XCTAssertEqual(request.httpMethod, "GET")
            started.fulfill()
            // Simulate a transport that still returns a response on cancellation.
            try? await Task.sleep(for: .seconds(5))
            return Data(#"{"voice_id":"abcdefghijklmnopqrst","category":"premade"}"#.utf8)
        }
        commentary.start(service)
        commentary.call(before: .start, move: move, speaker: .human)
        let old = try XCTUnwrap(commentary.pending)
        await fulfillment(of: [started], timeout: 3)
        commentary.call(before: .start, move: Move(from: 11, to: 27), speaker: .human)
        await old.value
        XCTAssertTrue(commentary.caption.contains("d2 to d4"))
        commentary.stop()
    }

    func testOnlyApprovedScriptReachesSpeech() async throws {
        let script = try script()
        let service = try cloud { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertFalse(body.contains("PRIVATE"))
            XCTAssertFalse(body.contains(Position.startFEN))
            if request.url?.host == "api.openai.com" {
                XCTAssertNil(request.value(forHTTPHeaderField: "xi-api-key"))
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer editor")
                XCTAssertTrue(body.contains("test-model"))
                return Data(#"{"choices":[{"message":{"content":"1"}}]}"#.utf8)
            }
            XCTAssertEqual(request.url?.host, "api.elevenlabs.io")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "xi-api-key"), "reader")
            if request.httpMethod == "GET" {
                return Data(#"{"voice_id":"abcdefghijklmnopqrst","category":"premade"}"#.utf8)
            }
            XCTAssertTrue(body.contains(script.choices[1]))
            return Data([1])
        }
        let (line, audio) = try await service.render(script)
        XCTAssertEqual(line, script.choices[1])
        XCTAssertEqual(audio, Data([1]))
    }

    func testFailClosed() async throws {
        XCTAssertNil(CommentaryCloud(openAI: "a", eleven: "b", model: "m", voice: voice, licensed: false))
        XCTAssertNil(CommentaryCloud(openAI: "a", eleven: "b", model: "m", voice: "../x", licensed: true))
        for category in ["cloned", "premade"] {
            let service = try cloud { request in
                if request.httpMethod == "GET" {
                    return Data("{\"voice_id\":\"abcdefghijklmnopqrst\",\"category\":\"\(category)\"}".utf8)
                }
                XCTAssertEqual(category, "premade")
                XCTAssertEqual(request.url?.host, "api.openai.com")
                return Data(#"{"choices":[{"message":{"content":"1 mate in 2"}}]}"#.utf8)
            }
            do {
                _ = try await service.render(script())
                XCTFail("Untrusted voice or text accepted")
            } catch { }
        }
    }

    @MainActor
    func testCancellationAndOfflineFallback() async throws {
        let commentary = Commentary()
        commentary.start(try cloud { _ in
            XCTFail("Stopped before debounce")
            throw URLError(.cancelled)
        })
        commentary.call(before: .start, move: move, speaker: .human)
        let old = try XCTUnwrap(commentary.pending)
        XCTAssertEqual(commentary.modeLabel, "Paid cloud voice")
        commentary.stop()
        XCTAssertEqual(commentary.modeLabel, "Commentary off")
        await old.value
        XCTAssertTrue(commentary.caption.isEmpty)
        commentary.start(try cloud { _ in throw URLError(.notConnectedToInternet) })
        commentary.call(before: .start, move: move, speaker: .human)
        await commentary.pending?.value
        XCTAssertTrue(commentary.caption.contains("human player"))
        XCTAssertTrue(commentary.status.contains("local captions only"))
        XCTAssertEqual(commentary.modeLabel, "Captions only")
    }
}
#endif
