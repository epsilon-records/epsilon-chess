#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class GameFeedbackTests: XCTestCase {
    func testCaptureHistoryFromCustomStart() throws {
        let start = try XCTUnwrap(Position(fen: "1r5k/P7/8/8/8/8/7K/1r6 w - - 0 1"))
        var game = GameRecord(start: start)
        XCTAssertTrue(game.captured(by: .white, through: 0).isEmpty)
        for uci in ["a7b8q", "b1b8"] {
            let move = try XCTUnwrap(game.current.legalMoves().first { $0.uci == uci })
            XCTAssertTrue(game.play(move))
        }
        XCTAssertEqual(game.captured(by: .white, through: 2), [Piece(.rook, .black)])
        XCTAssertTrue(game.captured(by: .black, through: 1).isEmpty)
        XCTAssertEqual(game.captured(by: .black, through: 2), [Piece(.queen, .white)])
        game.undo()
        XCTAssertTrue(game.captured(by: .black, through: 2).isEmpty)
    }

    func testSearchUsesRecordedScoreAndExternalHasNoProcedure() throws {
        var game = GameRecord()
        let decision = try XCTUnwrap(ProcedureEngine(limits: .fixed(depth: 2)).decide(game.start))
        XCTAssertTrue(game.play(decision.move))
        let choice = RecordedChoice(decision: decision, before: game.start, after: game.current)
        let score = try XCTUnwrap(decision.evaluation)
        XCTAssertTrue(choice.explanation.contains(score))
        let external = Decision(move: decision.move, san: decision.san, source: .quiet,
                                summary: "External", notes: [], line: decision.san, evaluation: score)
        let unknown = RecordedChoice(decision: external, before: game.start, after: game.current)
        XCTAssertEqual(unknown.sourceLabel, "Engine move")
        XCTAssertTrue(unknown.explanation.contains("without a Procedure trace"))
    }

    func testImportedEnPassant() throws {
        let game = try PGNImporter.importGame("1. e4 a6 2. e5 d5 3. exd6 *").game
        XCTAssertTrue(game.captured(by: .white, through: 4).isEmpty)
        XCTAssertEqual(game.captured(by: .white, through: 5), [Piece(.pawn, .black)])
    }

    @MainActor
    func testAutomaticVoiceAndNewGame() async throws {
        let defaults = UserDefaults.standard
        let key = "automaticCommentary"
        let old = defaults.object(forKey: key)
        defer { defaults.set(old, forKey: key) }
        defaults.removeObject(forKey: key)
        let model = GameModel(competitive: false, record: GameRecord(), human: .white, requestReply: { _ in })
        let move = Move(from: 12, to: 28)
        model.play(move)
        XCTAssertEqual(model.commentary.status, "Offline voice")
        XCTAssertTrue(model.commentary.caption.contains("e2 to e4"))
        model.commentary.stop()
        model.commentary.startIfAutomatic()
        XCTAssertFalse(model.commentary.enabled)
        let start = try PGNImporter.importGame("1. e4 e5 *")
        model.loadImportedGame(start)
        XCTAssertTrue(model.commentary.caption.isEmpty)
        model.play(Move(from: 6, to: 21))
        XCTAssertEqual(model.commentary.status, "Offline voice")
        defaults.set(false, forKey: key)
        model.loadImportedGame(try PGNImporter.importGame("1. e4 e5 *"))
        model.play(Move(from: 6, to: 21))
        XCTAssertFalse(model.commentary.enabled)
    }

    @MainActor
    func testRecordedBookAndCompetitiveVisibility() async throws {
        let move = Move(from: 12, to: 28)
        let book = Decision(move: move, san: "e4", source: .book, summary: "Book",
                            notes: [], line: "e4", evaluation: nil)
        for competitive in [false, true] {
            let model = GameModel(competitive: competitive, record: GameRecord(), human: .black,
                                  requestReply: { finish in finish(book) })
            if competitive {
                XCTAssertNil(model.lastChoice)
                XCTAssertNil(model.lastDecision)
                XCTAssertTrue(model.commentary.caption.isEmpty)
            } else {
                let choice = try XCTUnwrap(model.lastChoice)
                XCTAssertTrue(choice.explanation.contains("skipped search"))
                XCTAssertEqual(choice.before, Position.start.positionExplanation)
                XCTAssertEqual(choice.after, model.position.positionExplanation)
                model.reviewMove(0)
                XCTAssertNil(model.lastChoice)
            }
        }
    }
}
#endif
