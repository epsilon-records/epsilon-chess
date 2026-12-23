#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class GMTests: XCTestCase {
    @MainActor private func fixture(_ record: GameRecord = GameRecord(), competitive: Bool = false) -> GameModel {
        let suite = "GMTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return GameModel(
            competitive: competitive, record: record, human: record.current.sideToMove,
            defaults: defaults
        ) { _, _ in }
    }

    @MainActor func testCompetitiveLockout() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 *").game
        let restricted = fixture(game, competitive: true)
        for ply in [nil, 0, 1] {
            restricted.reviewMove(ply)
            restricted.gm.review(restricted)
            XCTAssertTrue(restricted.gm.turns.isEmpty)
        }
    }

    @MainActor func testEngineReviewAndPreviewIdentity() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 *").game
        let model = fixture(game)
        let chat = model.gm
        for ply in [nil, 1] {
            model.reviewMove(ply)
            let fen = model.position.fen
            chat.review(model)
            await chat.running?.value
            let turn = try XCTUnwrap(chat.turns.last)
            let facts = try XCTUnwrap(turn.facts)
            XCTAssertFalse(facts.explanation.isEmpty)
            XCTAssertFalse(facts.line.isEmpty)
            XCTAssertEqual(facts.snapshot.board.fen, fen)
            XCTAssertEqual(facts.snapshot.ply, ply ?? 2)
            let ids = facts.engineReferences.map(\.id)
            XCTAssertEqual(Set(ids).count, facts.line.count)
            XCTAssertEqual(chat.turns.last?.facts?.engineReferences.map(\.id), ids)
            XCTAssertEqual(model.position.fen, fen)
        }
        XCTAssertTrue(chat.turns[0].stale(model))
    }

    @MainActor func testInterruptedReviewCannotOverwriteRetry() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 *").game
        let model = fixture(game)
        let chat = model.gm
        chat.review(model) { snapshot in
            model.reviewMove(1)
            model.reviewMove(nil)
            return GMFacts(snapshot: snapshot, line: [], score: nil, explanation: "Obsolete")
        }
        await chat.running?.value
        XCTAssertNil(chat.turns.first?.facts)
        XCTAssertTrue(chat.turns.first?.status?.contains("stopped") == true)
        chat.review(model)
        await chat.running?.value
        XCTAssertNotNil(chat.turns.last?.facts)
        XCTAssertEqual(chat.turns.count, 2)
        chat.reset()
        XCTAssertTrue(chat.turns.isEmpty)
    }

    @MainActor func testReviewScoresUseEnginePerspective() async throws {
        let board = try XCTUnwrap(Position(fen: "4k3/6pp/2P5/8/8/8/8/4K3 w - - 0 1"))
        let model = fixture(GameRecord(start: board))
        let facts = GMFacts(snapshot: GMPosition(model), line: [], score: "+1.2", explanation: "Score +1.2")
        XCTAssertEqual(facts.score, "-1.2")
        XCTAssertTrue(facts.explanation.hasPrefix("Score -1.2"))
        XCTAssertTrue(facts.explanation.hasSuffix("Position -72 cp · Material +115 cp"))
    }

    @MainActor func testStopBeforeSearch() async {
        let model = fixture()
        let chat = model.gm
        chat.review(model)
        let task = chat.running
        chat.stop()
        await task?.value
        XCTAssertEqual(chat.turns.last?.status, "Stopped")
        XCTAssertNil(chat.turns.last?.facts)
    }
}
#endif
