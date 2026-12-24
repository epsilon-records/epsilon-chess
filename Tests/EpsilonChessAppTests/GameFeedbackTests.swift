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
        XCTAssertEqual(CaptureSummary(record: game, ply: 1).lead(for: .white), 5)
        XCTAssertEqual(CaptureSummary(record: game, ply: 2).lead(for: .black), 4)
        XCTAssertNil(CaptureSummary(record: game, ply: 2).lead(for: .white))
        game.undo()
        XCTAssertEqual(CaptureSummary(record: game, ply: 2).lead(for: .white), 5)
        XCTAssertTrue(game.captured(by: .black, through: 2).isEmpty)
    }

    func testEqualCapturesHideBothLeads() throws {
        var game = GameRecord()
        XCTAssertTrue(CaptureSummary(record: game, ply: 0).isEmpty)
        for uci in ["e2e4", "d7d5", "e4d5", "d8d5"] {
            let move = try XCTUnwrap(game.current.legalMoves().first { $0.uci == uci })
            XCTAssertTrue(game.play(move))
        }
        let tied = CaptureSummary(record: game, ply: 4)
        XCTAssertFalse(tied.isEmpty)
        XCTAssertNil(tied.lead(for: .white))
        XCTAssertNil(tied.lead(for: .black))
        XCTAssertEqual(CaptureSummary(record: game, ply: 3).lead(for: .white), 1)
    }

    func testSearchUsesRecordedScoreAndExternalHasNoProcedure() throws {
        var game = GameRecord()
        let decision = try XCTUnwrap(ProcedureEngine(limits: .fixed(depth: 2)).decide(game.start))
        XCTAssertTrue(game.play(decision.move))
        let choice = RecordedChoice(decision: decision, before: game.start, after: game.current)
        let score = try XCTUnwrap(decision.evaluation)
        let shown = try XCTUnwrap(Reasoning(side: .white).search(score, mover: .white))
        XCTAssertTrue(choice.explanation(for: .white).contains(shown))
        let external = Decision(
            move: decision.move, san: decision.san, source: .quiet,
            summary: "External", notes: [], line: decision.san, evaluation: score)
        let unknown = RecordedChoice(decision: external, before: game.start, after: game.current)
        XCTAssertEqual(unknown.sourceLabel, "Engine move")
        XCTAssertTrue(unknown.explanation(for: .white).contains("without a Procedure trace"))
    }

    func testImportedEnPassant() throws {
        let game = try PGNImporter.importGame("1. e4 a6 2. e5 d5 3. exd6 *").game
        XCTAssertTrue(game.captured(by: .white, through: 4).isEmpty)
        XCTAssertEqual(game.captured(by: .white, through: 5), [Piece(.pawn, .black)])
    }

    func testUndoRecordedScoreBeforeRemovingAnnotatedCapture() throws {
        var game = try PGNImporter.importGame("1. e4 d5 2. exd5 {capture} 1-0").game
        XCTAssertEqual(game.result?.kind, "recorded")
        game.undo()
        XCTAssertNil(game.result)
        XCTAssertEqual(game.captured(by: .white, through: 3), [Piece(.pawn, .black)])
        XCTAssertEqual(game.pgnAnnotations[3], ["{capture}"])
        game.undo()
        XCTAssertTrue(game.captured(by: .white, through: 3).isEmpty)
        XCTAssertNil(game.pgnAnnotations[3])
    }

    @MainActor
    func testImportAndRestoreRebuildCapturesWithoutReplayingFeedback() async throws {
        let defaults = UserDefaults.standard
        let keys = ["savedCurrentGame", "interruptedMatch.v1", "boardAnnotations.v1"]
        let saved = keys.map { defaults.object(forKey: $0) }
        let liveQuality = AppSettings.shared.liveQuality
        defer {
            AppSettings.shared.liveQuality = liveQuality
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        AppSettings.shared.liveQuality = true
        let imported = GameModel(competitive: false)
        imported.reactionAudio = playbackSpy { _ in XCTFail("Replayed imported reaction") }
        try imported.importPGN(read: { "1. e4 e5 2. Nf3 Nc6 3. Nxe5 {capture} *" }, confirm: { true })
        let restored = GameModel(competitive: false)
        restored.reactionAudio = playbackSpy { _ in XCTFail("Replayed restored reaction") }
        for game in [imported, restored] {
            game.requestDisplayedQuality()
            let deadline = ContinuousClock.now + .seconds(5)
            while game.displayedQuality == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(game.displayedQuality?.label, "Blunder")
            XCTAssertTrue(game.commentary.caption.isEmpty)
            XCTAssertNil(game.lastChoice)
            XCTAssertEqual(game.record.captured(by: .white, through: 5), [Piece(.pawn, .black)])
            XCTAssertEqual(game.record.pgnAnnotations[5], ["{capture}"])
        }
    }

    @MainActor
    func testEditorReplacementResetsCapturedPiecesAndPendingFeedback() async throws {
        let settings = AppSettings.shared
        let saved = (settings.liveQuality, settings.learnOpeningMoves, settings.timeControl, settings.soundsEnabled)
        defer {
            (settings.liveQuality, settings.learnOpeningMoves, settings.timeControl, settings.soundsEnabled) = saved
        }
        settings.liveQuality = true
        settings.learnOpeningMoves = false
        settings.timeControl = nil
        settings.soundsEnabled = false

        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 Nc6 *").game
        let capture = try XCTUnwrap(game.current.legalMoves().first { $0.uci == "f3e5" })
        let model = GameModel(competitive: false, record: game, human: .white, requestReply: { finish in finish(nil) })
        model.commentary.start(speak: false)
        model.reactionAudio = playbackSpy { _ in XCTFail("Stale reaction after board replacement") }
        model.play(capture)
        let session = try XCTUnwrap(model.editorSession)
        let draft = PositionDraft(session.position)
        XCTAssertFalse(model.playDraft(draft, session: session, confirmed: false))
        XCTAssertEqual(model.record.captured(by: .white, through: 5), [Piece(.pawn, .black)])
        XCTAssertTrue(model.commentary.caption.isEmpty)

        // Confirm the same board as a fresh start before classification completes.
        XCTAssertTrue(model.playDraft(draft, session: session, confirmed: true))
        XCTAssertEqual(model.record.start.fen, session.position.fen)
        XCTAssertTrue(model.record.captured(by: .white, through: 5).isEmpty)
        XCTAssertTrue(model.commentary.caption.isEmpty)
        XCTAssertNil(model.lastChoice)
        XCTAssertTrue(model.qualities.isEmpty)
        XCTAssertFalse(model.canContinueEditing(session))

        // Let the classifier run again at ply one in the replacement game.
        model.commentary.start(speak: false)
        let reply = try XCTUnwrap(model.position.legalMoves().first { $0.uci == "c6e5" })
        model.play(reply)
        let deadline = ContinuousClock.now + .seconds(5)
        while model.displayedQuality == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(model.displayedQuality)
        XCTAssertNil(model.qualities[5])
        XCTAssertTrue(model.commentary.caption.isEmpty)
        XCTAssertEqual(model.record.captured(by: .black, through: 1), [Piece(.knight, .white)])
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
        XCTAssertTrue(model.commentary.enabled)
        defaults.set(false, forKey: key)
        model.commentary.automaticChanged(permitted: true)
        XCTAssertFalse(model.commentary.enabled)
        defaults.set(true, forKey: key)
        model.commentary.automaticChanged(permitted: false)
        XCTAssertFalse(model.commentary.enabled)
        model.commentary.startIfAutomatic()
        XCTAssertEqual(model.commentary.status, "Offline voice")
        XCTAssertTrue(model.commentary.caption.isEmpty)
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
        let book = Decision(
            move: move, san: "e4", source: .book, summary: "Book",
            notes: [], line: "e4", evaluation: nil)
        for competitive in [false, true] {
            let model = GameModel(
                competitive: competitive, record: GameRecord(), human: .black,
                requestReply: { finish in finish(book) })
            if competitive {
                XCTAssertNil(model.lastChoice)
                XCTAssertNil(model.lastDecision)
                XCTAssertTrue(model.commentary.caption.isEmpty)
            } else {
                let choice = try XCTUnwrap(model.lastChoice)
                XCTAssertTrue(choice.explanation(for: .white).contains("skipped search"))
                XCTAssertEqual(choice.before.fen, Position.start.fen)
                XCTAssertEqual(choice.after.fen, model.position.fen)
                model.reviewMove(0)
                XCTAssertNil(model.lastChoice)
            }
        }
    }
}
#endif
