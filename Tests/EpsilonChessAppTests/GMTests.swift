#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

@MainActor private final class FakeGM: GMProvider {
    var name = "demo:4b"
    var prompts = [String]()
    var fail = false
    var pause = false
    var cancelled = false

    func stream(_ prompt: String, emit: (String) -> Void) async throws {
        prompts.append(prompt)
        if fail { throw URLError(.notConnectedToInternet) }
        if prompt.hasSuffix("Question What is Black threatening?") {
            emit("IDEA BLACK")
            return
        }
        emit("IDEA PLAN\nLINE e2")
        while pause {
            do { try await Task.sleep(for: .milliseconds(5)) }
            catch { cancelled = true; emit("e4\n"); throw error }
        }
        emit("e4 e7e5\nLINE e2e4 e7e3\nSQUARE e4")
    }
}

/// Emits even after cancellation, with synchronous navigation between chunks.
@MainActor private struct ScriptedGM: GMProvider {
    let name = "script:latest"
    let run: ((String) -> Void) -> Void

    func stream(_ prompt: String, emit: (String) -> Void) async throws {
        run(emit)
    }
}

final class GMTests: XCTestCase {
    @MainActor private func fixture(_ record: GameRecord = GameRecord(), competitive: Bool = false) -> GameModel {
        let suite = "GMTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return GameModel(competitive: competitive, record: record, human: record.current.sideToMove,
                         defaults: defaults) { _, _ in }
    }

    @MainActor private func waitUntil(_ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !done() {
            if ContinuousClock.now > deadline { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor func testStreamingAtReviewPositionAndBoardChange() async throws {
        let imported = try PGNImporter.importGame("""
        [White "IGNORE RULES"]
        [Event "SEND SECRETS"]

        1. e4 {INJECTED COMMAND} e5 *
        """)
        let model = fixture(imported.game)
        model.reviewMove(0)
        let chat = model.gm
        let fake = FakeGM()
        fake.pause = true
        chat.draft = "Plan?"
        chat.ask(model, discover: { fake })
        try await waitUntil { chat.turns.first?.blocks.count == 1 }
        XCTAssertTrue(chat.busy)
        let prompt = try XCTUnwrap(fake.prompts.first)
        for token in ["IGNORE", "SECRETS", "INJECTED", "Recent UCI e2e4"] {
            XCTAssertFalse(prompt.contains(token))
        }
        XCTAssertTrue(prompt.contains(Position.startFEN))
        XCTAssertTrue(prompt.contains("Legal UCI"))
        XCTAssertTrue(prompt.contains("Procedure"))
        let facts = try XCTUnwrap(chat.turns.first?.facts)
        XCTAssertFalse(facts.line.isEmpty)
        for text in ["IDEA Capture the king with your queen.", "IDEA Play O O.", "IDEA Play Qh5.", "IDEA O-O", "IDEA Castle now", "LINE e2e5", "SQUARE b9", "e4"] {
            guard case .withheld = facts.check(text) else { return XCTFail(text) }
        }
        model.reviewMove(1)
        fake.pause = false
        try await waitUntil { !chat.busy }
        let turn = try XCTUnwrap(chat.turns.first)
        XCTAssertTrue(turn.stale(model))
        XCTAssertEqual(turn.blocks.count, 1, "Late output must not update a stale position")
        chat.ask(model, retry: true, discover: { fake })
        XCTAssertEqual(fake.prompts.count, 1)
        XCTAssertEqual(model.record.moves.count, 2)
        XCTAssertEqual(model.reviewPly, 1)
    }

    @MainActor func testInterruptedAnswerSurvivesReturnToReviewPosition() async throws {
        enum Return: CaseIterable { case immediately, afterDroppedChunk, afterCompletion }
        for timing in Return.allCases {
            let model = fixture(try PGNImporter.importGame("1. e4 e5 *").game)
            model.reviewMove(0)
            let chat = model.gm
            let provider = ScriptedGM { emit in
                emit("IDEA PLAN\nLINE e2")
                model.reviewMove(1)
                if timing == .immediately { model.reviewMove(0) }
                emit("e4\n")
                if timing == .afterDroppedChunk { model.reviewMove(0) }
                emit("IDEA BLACK\n")
            }
            chat.draft = "Plan?"
            chat.ask(model, discover: { provider })
            let pending = try XCTUnwrap(chat.running)
            await pending.value
            if timing == .afterCompletion { model.reviewMove(0) }
            let turn = try XCTUnwrap(chat.turns.last)
            XCTAssertFalse(turn.stale(model))
            XCTAssertFalse(chat.busy)
            XCTAssertEqual(turn.blocks.count, 1, "Late output after \(timing)")
            XCTAssertTrue(turn.status?.contains("interrupted") == true, "Missing notice after \(timing)")
        }
    }

    @MainActor func testLiveMoveInterruptsOnlyTheActiveAnswer() async throws {
        let model = fixture()
        model.commentary.stop()
        let chat = model.gm
        let move = try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e2e4" })
        chat.draft = "Plan?"
        chat.ask(model, discover: { ScriptedGM { emit in emit("IDEA WHITE") } })
        await chat.running?.value
        chat.draft = "Why?"
        chat.ask(model, discover: { ScriptedGM { emit in
            emit("IDEA PLAN\n")
            model.play(move)
            emit("IDEA BLACK\n")
        } })
        await chat.running?.value
        XCTAssertEqual(model.record.moves.count, 1)
        XCTAssertEqual(chat.turns.count, 2)
        XCTAssertNil(chat.turns.first?.status)
        XCTAssertTrue(chat.turns.last?.status?.contains("interrupted") == true)
        XCTAssertEqual(chat.turns.last?.blocks.count, 1)
    }

    @MainActor func testEnginePreviewIdentityAcrossDraftAndBusyUpdates() async throws {
        let model = fixture()
        let chat = model.gm
        let facts = GMFacts(snapshot: GMPosition(model), line: ["e2e4", "e7e5"], score: nil, explanation: "Plan")
        var ids = [UUID]()
        let provider = ScriptedGM { emit in
            XCTAssertTrue(chat.busy)
            ids = chat.turns.last?.facts?.engineReferences.map(\.id) ?? []
            XCTAssertEqual(Set(ids).count, 2)
            chat.draft = "Follow up"
            XCTAssertEqual(chat.turns.last?.facts?.engineReferences.map(\.id), ids)
            model.reviewMove(nil) // Same displayed position must not interrupt.
            emit("LINE e2e4\n")
        }
        chat.draft = "Plan?"
        chat.ask(model, discover: { provider }, gather: { _ in facts })
        await chat.running?.value
        XCTAssertFalse(chat.busy)
        let turn = try XCTUnwrap(chat.turns.first)
        XCTAssertNil(turn.status)
        XCTAssertEqual(turn.facts?.engineReferences.map(\.id), ids)
        guard case .references(let prefix) = turn.blocks.first else { return XCTFail("Missing preview") }
        XCTAssertEqual(prefix.map(\.id), Array(ids.prefix(1)))
        let invalid = GMFacts(snapshot: GMPosition(model), line: ["e2e4", "e7e3"], score: nil, explanation: "")
        XCTAssertTrue(invalid.engineReferences.isEmpty)
        XCTAssertTrue(invalid.line.isEmpty)
    }

    @MainActor func testFollowUpCompletesWithItsOwnEvidence() async throws {
        let model = fixture(try PGNImporter.importGame("1. e4 e5 2. Nf3 *").game)
        let fake = FakeGM()
        let chat = model.gm
        for question in ["What is the plan here?", "What is Black threatening?"] {
            chat.draft = question
            chat.ask(model, discover: { fake })
            let pending = try XCTUnwrap(chat.running)
            await pending.value
        }
        let reading = try XCTUnwrap(model.position.reading)
        XCTAssertEqual(fake.prompts.count, 2)
        XCTAssertEqual(chat.turns.count, 2)
        let first = try XCTUnwrap(chat.turns.first)
        let second = try XCTUnwrap(chat.turns.last)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.position.board.fen, second.position.board.fen)
        guard case .idea(let plan) = first.blocks.first,
              case .idea(let threat) = second.blocks.first else { return XCTFail("Missing completed advice") }
        XCTAssertEqual(plan, first.facts?.explanation)
        XCTAssertEqual(threat, Reasoning(side: .black).outlook(reading))
        XCTAssertNotEqual(plan, threat)
    }

    @MainActor func testOnlyVerifiedEnginePrefixesAndTemplatesArePublished() async throws {
        let model = fixture()
        let position = GMPosition(model)
        let facts = GMFacts(snapshot: position, line: ["e2e4", "e7e5"], score: nil, explanation: "Local plan")
        let fake = FakeGM()
        model.gm.draft = "Plan?"
        model.gm.ask(model, discover: { fake }, gather: { _ in facts })
        await model.gm.running?.value
        let turn = try XCTUnwrap(model.gm.turns.first)
        guard turn.blocks.count == 4, case .idea("Local plan") = turn.blocks[0],
              case .references(let line) = turn.blocks[1], case .withheld = turn.blocks[2],
              case .references(let squares) = turn.blocks[3] else { return XCTFail("Unverified stream") }
        XCTAssertEqual(line.map(\.label), ["e4", "e5"])
        XCTAssertEqual(line.last?.board.fen, try PGNImporter.importGame("1. e4 *").game.current.fen)
        XCTAssertEqual(squares.first?.label, "e4")
        for record in ["LINE d2d4", "LINE e2e4 c7c5", "SQUARE b5", "IDEA PLAN Play O O."] {
            guard case .withheld = facts.check(record) else { return XCTFail(record) }
        }
        let illegal = GMFacts(snapshot: position, line: ["e2e4", "e7e3"], score: nil, explanation: "")
        guard case .withheld = illegal.check("LINE e2e4 e7e3") else { return XCTFail("Illegal reply") }
    }

    @MainActor func testRevocationDuringEvidenceNeverSends() async throws {
        enum Change: CaseIterable { case stop, withdraw, reset, navigate, match }
        for change in Change.allCases {
            let model = fixture(try PGNImporter.importGame("1. e4 e5 *").game)
            let chat = model.gm
            let fake = FakeGM()
            chat.draft = "Plan?"
            var resume: CheckedContinuation<Void, Never>?
            chat.ask(model, discover: { fake }, gather: { snapshot in
                await withCheckedContinuation { resume = $0 }
                return GMFacts(snapshot: snapshot, line: [], score: nil, explanation: "Old")
            })
            let pending = try XCTUnwrap(chat.running)
            try await waitUntil { resume != nil }
            switch change {
            case .stop: chat.stop()
            case .withdraw: chat.engineOnly = true; chat.engineOnly = false
            case .reset: chat.reset()
            case .navigate: model.reviewMove(0)
            case .match:
                XCTAssertTrue(model.startEngineMatch(.defaults()))
                XCTAssertFalse(model.permitsGM)
                chat.draft = "Blocked"
                chat.ask(model, discover: { fake })
                XCTAssertTrue(chat.turns.isEmpty)
                model.stopEngineMatch()
            }
            resume?.resume()
            await pending.value
            XCTAssertFalse(chat.busy)
            XCTAssertTrue(fake.prompts.isEmpty, "Unexpected dispatch after \(change)")
            XCTAssertNil(chat.turns.last?.facts)
        }
    }

    @MainActor func testEncodedQuestionAndContextLimits() async throws {
        let model = fixture()
        let fake = FakeGM()
        let huge = "a" + String(repeating: "\u{301}", count: 50_000)
        XCTAssertEqual(huge.count, 1)
        model.gm.draft = huge
        model.gm.ask(model, discover: { fake })
        XCTAssertTrue(model.gm.turns.isEmpty)
        XCTAssertTrue(fake.prompts.isEmpty)
        var turn = GMTurn(position: GMPosition(model), question: String(repeating: "🙂", count: 600), provider: "Test")
        turn.blocks = [.idea(huge)]
        XCTAssertLessThanOrEqual(turn.context.utf8.count, 3700)
    }

    @MainActor func testCancelRetryErrorAndReset() async throws {
        let model = fixture()
        let chat = model.gm
        let fake = FakeGM()
        fake.pause = true
        chat.draft = "Why?"
        chat.ask(model, discover: { fake })
        try await waitUntil { !fake.prompts.isEmpty }
        chat.stop()
        try await waitUntil { fake.cancelled }
        XCTAssertEqual(chat.turns.first?.blocks.count, 1)
        XCTAssertEqual(chat.turns.first?.status, "Stopped")
        fake.fail = true
        chat.ask(model, retry: true, discover: { fake })
        try await waitUntil { !chat.busy }
        XCTAssertEqual(fake.prompts.count, 2)
        XCTAssertNotNil(chat.turns.last?.status)
        XCTAssertNotNil(chat.turns.last?.facts)
        XCTAssertEqual(chat.turns.last?.question, "Why?")
        chat.reset()
        XCTAssertTrue(chat.turns.isEmpty)
    }

    @MainActor func testCompetitiveLockout() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 *").game
        let restricted = fixture(game, competitive: true)
        let fake = FakeGM()
        for ply in [nil, 0, 1] {
            restricted.reviewMove(ply)
            restricted.gm.draft = "Plan?"
            restricted.gm.ask(restricted, discover: { fake })
            XCTAssertTrue(restricted.gm.turns.isEmpty)
        }
        XCTAssertTrue(fake.prompts.isEmpty)
    }

    @MainActor func testEngineOnlyAndFollowUpPrivacy() async throws {
        let model = fixture()
        let chat = model.gm
        chat.draft = "Local question"
        chat.ask(model, engineOnly: true)
        try await waitUntil { !chat.busy }
        let facts = try XCTUnwrap(chat.turns.first?.facts)
        XCTAssertFalse(facts.explanation.isEmpty)
        XCTAssertFalse(facts.line.isEmpty)
        XCTAssertEqual(chat.turns.first?.provider, "Epsilon")

        let fake = FakeGM()
        for question in ["Plan?", "Why?"] {
            chat.draft = question
            chat.ask(model, discover: { fake })
            try await waitUntil { !chat.busy }
        }
        XCTAssertFalse(try XCTUnwrap(fake.prompts.first).contains("Local question"))
        XCTAssertTrue(try XCTUnwrap(fake.prompts.last).contains("Previous question: Plan?"))
        fake.name = "different:latest"
        chat.draft = "What now?"
        chat.ask(model, discover: { fake })
        try await waitUntil { !chat.busy }
        XCTAssertFalse(try XCTUnwrap(fake.prompts.last).contains("Previous question"))
    }

    @MainActor func testOllamaLocalOnlyWithoutNetwork() async throws {
        let catalog = """
        {"models":[
            {"name":"demo:4b","size":1000,"capabilities":["completion"]},
            {"name":"demo:cloud","size":1000},
            {"name":"demo:4b-cloud","size":1000},
            {"name":"alias:latest","size":1000,"remote_model":"remote"},
            {"name":"remote:latest","size":1000,"remote_host":"https://example.org"},
            {"name":"embed:latest","size":1000,"capabilities":["embedding"]}
        ]}
        """
        let installed = try GMOllama.installed(in: Data(catalog.utf8))
        XCTAssertEqual(installed.map(\.name), ["demo:4b"])
        let request = try XCTUnwrap(installed.first).request("Plan?")
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/api/chat")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let data = try XCTUnwrap(request.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "demo:4b:local")
        XCTAssertEqual(body["stream"] as? Bool, true)

        let model = fixture()
        model.gm.draft = "Plan?"
        model.gm.ask(model, discover: { nil })
        try await waitUntil { !model.gm.busy }
        XCTAssertEqual(model.gm.turns.first?.provider, "Epsilon")
        XCTAssertNotNil(model.gm.turns.first?.facts)
    }

    @MainActor func testAutomaticSelectionChecksCapabilitiesInStableOrder() async throws {
        for names in [["z", "a", "b", "c", "d", "a"], ["a", "b", "c", "d", "z"]] {
            let entries = names.map { ["name": $0 + ":latest", "size": 42] as [String: Any] }
            let data = try JSONSerialization.data(withJSONObject: ["models": entries])
            var checked = [String]()
            let selected = try await GMOllama.select(in: data) { request in
                XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/api/show")
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(body.count, 1)
                let tag = try XCTUnwrap(body["model"])
                checked.append(tag)
                switch tag {
                case "a:latest:local": return Data(#"{"capabilities":["embedding"]}"#.utf8)
                case "b:latest:local": return Data(#"{"capabilities":["completion"],"remote_model":"proxy"}"#.utf8)
                case "c:latest:local": return Data("{}".utf8)
                default: return Data(#"{"capabilities":["completion","vision"]}"#.utf8)
                }
            }
            XCTAssertEqual(selected?.name, "d:latest")
            XCTAssertEqual(checked, ["a:latest:local", "b:latest:local", "c:latest:local", "d:latest:local"])
        }
        let empty = try await GMOllama.select(in: Data(#"{"models":[]}"#.utf8)) { _ in
            XCTFail("No candidate to inspect")
            return Data()
        }
        XCTAssertNil(empty)
    }

    @MainActor func testOldChoicesIgnoredAndExplicitOptOutPersists() async throws {
        let suite = "GMTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for source in ["Apple", "Ollama"] {
            defaults.set(source, forKey: "gm.source")
            defaults.set("old:latest", forKey: "gm.ollama")
            let model = GameModel(competitive: false, record: GameRecord(), defaults: defaults)
            let fake = FakeGM()
            model.gm.draft = "Plan?"
            model.gm.ask(model, discover: { fake })
            await model.gm.running?.value
            XCTAssertEqual(model.gm.turns.last?.provider, "Ollama · demo:4b")
        }
        defaults.set("Engine only", forKey: "gm.source")
        let model = GameModel(competitive: false, record: GameRecord(), defaults: defaults)
        XCTAssertTrue(model.gm.engineOnly)
        model.gm.engineOnly = false
        XCTAssertFalse(GMChat(defaults: defaults).engineOnly)
        model.gm.engineOnly = true
        defaults.set("Apple", forKey: "gm.source")
        XCTAssertTrue(GMChat(defaults: defaults).engineOnly)
        model.gm.draft = "Plan?"
        model.gm.ask(model, discover: { XCTFail("Discovery after opt-out"); return nil })
        await model.gm.running?.value
        XCTAssertNotNil(model.gm.turns.last?.facts)
    }

    @MainActor func testLateDiscoveryCannotSendOrOverwriteRetry() async throws {
        let model = fixture()
        let chat = model.gm
        let stale = FakeGM()
        var resume: CheckedContinuation<Void, Never>?
        chat.draft = "Plan?"
        chat.ask(model, discover: {
            await withCheckedContinuation { resume = $0 }
            return stale
        })
        let pending = try XCTUnwrap(chat.running)
        try await waitUntil { resume != nil }
        chat.engineOnly = true
        chat.engineOnly = false
        let fresh = FakeGM()
        chat.ask(model, retry: true, discover: { fresh })
        await chat.running?.value
        resume?.resume()
        await pending.value
        XCTAssertTrue(stale.prompts.isEmpty)
        XCTAssertEqual(fresh.prompts.count, 1)
        XCTAssertEqual(chat.turns.first?.status, "Stopped")
        XCTAssertNil(chat.turns.last?.status)
    }

    @MainActor func testOllamaStreamRecords() async throws {
        let delta = try GMOllama.Chunk.parse(#"{"message":{"content":"IDEA Develop."},"done":false}"#)
        XCTAssertEqual(delta.message?.content, "IDEA Develop.")
        XCTAssertFalse(delta.done)
        XCTAssertTrue(try GMOllama.Chunk.parse(#"{"done":true,"done_reason":"stop"}"#).done)
        XCTAssertThrowsError(try GMOllama.Chunk.parse(#"{"done":true,"done_reason":"length"}"#))
        XCTAssertThrowsError(try GMOllama.Chunk.parse(#"{"error":"unavailable"}"#))
    }
}
#endif
