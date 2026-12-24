#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

@MainActor
final class EloLimitTests: XCTestCase {
    func testExternalOnlyPairOmitsEloWithoutChangingPlayPreference() throws {
        let settings = AppSettings.shared
        let saved = settings.eloLimit
        let keys = ["engineMatchSettings.v1", "engineMatchReports.v1"]
        let original = keys.map { UserDefaults.standard.object(forKey: $0) }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            settings.eloLimit = saved
            for (key, value) in zip(keys, original) { UserDefaults.standard.set(value, forKey: key) }
            try? FileManager.default.removeItem(at: file)
        }
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        settings.eloLimit = 1500
        var replies: [GameModel.ReplyHandler] = []
        let model = GameModel(competitive: true, record: GameRecord(), human: .white) { engine, reply in
            XCTAssertNil(engine.limits.eloLimit)
            replies.append(reply)
        }
        defer { model.newLocalGame() }
        var draft = model.engineMatchDraft
        XCTAssertEqual(draft.eloLimit, 1500)
        draft.firstEngine = EngineMatchSide(choice: .external, executablePath: file.path)
        XCTAssertEqual(draft.effectiveEloLimit, 1500)
        draft.secondEngine = draft.firstEngine
        XCTAssertNil(draft.effectiveEloLimit)
        XCTAssertTrue(model.startEngineMatch(draft))
        XCTAssertNil(model.preferredEngineMatchSettings.eloLimit)
        for _ in 0..<2 {
            for uci in ["f2f3", "e7e5", "g2g4", "d8h4"] {
                let move = try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci })
                let reply = try XCTUnwrap(replies.popLast())
                reply(
                    Decision(
                        move: move, san: model.position.san(move), source: .quiet,
                        summary: "", notes: [], line: "", evaluation: nil))
            }
        }
        let report = try XCTUnwrap(model.latestEngineMatchReport)
        XCTAssertNil(report.settings.eloLimit)
        let encoded = try JSONEncoder().encode(report)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("eloLimit"))
        XCTAssertEqual(report.games.count, 2)
        XCTAssertEqual(settings.eloLimit, 1500)
    }

    func testDiscardingDraftDoesNotChangePlayAndMatchLimitIsFrozen() throws {
        let settings = AppSettings.shared
        let saved = settings.eloLimit
        let keys = ["engineMatchSettings.v1", "engineMatchReports.v1"]
        let original = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            settings.eloLimit = saved
            for (key, value) in zip(keys, original) { UserDefaults.standard.set(value, forKey: key) }
        }
        settings.eloLimit = 1400
        var replies: [GameModel.ReplyHandler] = []
        var limits: [Int?] = []
        let model = GameModel(competitive: true, record: GameRecord(), human: .white) { engine, reply in
            limits.append(engine.limits.eloLimit)
            replies.append(reply)
        }
        defer { model.newLocalGame() }
        var draft = model.engineMatchDraft
        draft.eloLimit = 1000
        XCTAssertEqual(settings.eloLimit, 1400)
        XCTAssertEqual(model.engineMatchDraft.eloLimit, 1400)
        XCTAssertTrue(model.startEngineMatch(draft))
        settings.eloLimit = 2000
        for _ in 0..<2 {
            for uci in ["f2f3", "e7e5", "g2g4", "d8h4"] {
                let move = try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci })
                let reply = try XCTUnwrap(replies.popLast())
                reply(
                    Decision(
                        move: move, san: model.position.san(move), source: .quiet,
                        summary: "", notes: [], line: "", evaluation: nil))
            }
        }
        XCTAssertEqual(limits, Array(repeating: 1000, count: 8))
        XCTAssertEqual(model.latestEngineMatchReport?.settings.eloLimit, 1000)
        XCTAssertEqual(model.engineMatchDraft.eloLimit, 2000)
    }

    func testPlayAndMatchReceiveTheSameOptionalLimit() {
        let settings = AppSettings.shared
        let saved = settings.eloLimit
        let match = UserDefaults.standard.object(forKey: "engineMatchSettings.v1")
        defer {
            settings.eloLimit = saved
            UserDefaults.standard.set(match, forKey: "engineMatchSettings.v1")
        }
        settings.eloLimit = 1000
        XCTAssertEqual(settings.untimedLimits.eloLimit, 1000)
        var received: Int?
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { engine, _ in
            received = engine.limits.eloLimit
        }
        XCTAssertTrue(model.startEngineMatch(model.engineMatchDraft))
        XCTAssertEqual(received, 1000)
        model.stopEngineMatch()
        model.newLocalGame()
        settings.eloLimit = nil
        XCTAssertNil(settings.untimedLimits.eloLimit)
    }
}
#endif
