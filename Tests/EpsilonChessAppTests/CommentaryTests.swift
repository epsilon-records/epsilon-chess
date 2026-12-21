#if os(macOS)
@testable import ChessCore
import XCTest
import AVFoundation
@testable import EpsilonChessApp

final class CommentaryTests: XCTestCase {
    private let move = Move(from: 12, to: 28)

    func testBundledLevyCallsDecodeOffline() throws {
        for id in ["sacrifice-rook", "sacrifice-queen", "sacrifice-bishop", "sacrifice-knight",
                   "sacrifice-pawn", "blunder", "mate", "offer", "missed-mate", "save",
                   "swing", "promotion", "en-passant", "tactic"] {
            let url = try XCTUnwrap(CoreResources.url(for: "levy-\(id)", extension: "mp3"), id)
            let clip = try AVAudioPlayer(contentsOf: url)
            XCTAssertGreaterThan(clip.duration, 0.5, id)
            XCTAssertLessThan(clip.duration, 5, id)
        }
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

    func testTempoClassificationDoesNotLabelOrdinaryMoves() throws {
        func script(_ source: DecisionSource, _ san: String) -> CommentaryScript? {
            let decision = Decision(move: move, san: san, source: source, summary: "",
                                    notes: [], line: "", evaluation: nil)
            return CommentaryScript(before: .start, move: move, speaker: .epsilon(decision),
                                    quality: nil)
        }

        XCTAssertNil(script(.quiet, "e4"))
        XCTAssertNil(script(.check, "Nc3+"))
        XCTAssertNil(script(.attack, "Nf3"))
        XCTAssertEqual(script(.tempo, "Ng5")?.clipID, "tactic")
        XCTAssertTrue(script(.tempo, "Ng5")?.choices.first?.contains("tempo") == true)
    }

    private let blunder = MoveQuality(label: "Blunder", loss: 280)

    func testSelectiveAndLegal() throws {
        let stray = StepNote(step: .fork, text: "PRIVATE", decisive: true)
        let decision = Decision(move: move, san: "e4", source: .neural, summary: "PRIVATE",
                                notes: [stray], line: "PRIVATE", evaluation: "PRIVATE")
        for speaker in [MoveSpeaker.human, .external, .epsilon(decision)] {
            for label in ["Book", "Best", "Good", "Inaccuracy", "Mistake"] {
                XCTAssertNil(CommentaryScript(before: .start, move: move, speaker: speaker,
                                              quality: MoveQuality(label: label, loss: nil)))
            }
        }
        let wrong = Decision(move: move, san: "d4", source: .fork, summary: "", notes: [], line: "", evaluation: nil)
        XCTAssertNil(CommentaryScript(before: .start, move: move, speaker: .epsilon(wrong), quality: blunder))
        XCTAssertNil(CommentaryScript(before: .start, move: Move(from: 12, to: 44), speaker: .human, quality: blunder))
        XCTAssertEqual(CommentaryScript(before: .start, move: move, speaker: .human,
                                         quality: blunder)?.clipID, "blunder")
        for moment in ["swing", "missedMate"] {
            let quality = MoveQuality(label: "Mistake", loss: 150, moment: moment)
            let script = try XCTUnwrap(CommentaryScript(before: .start, move: move, speaker: .human, quality: quality))
            XCTAssertEqual(script.priority, moment == "swing" ? 2 : 4)
        }
    }

    func testNonMateSacrificeTradeAndDeclinableOffer() async throws {
        for (fen, uci, expected) in [
            ("1kb5/5q2/1K6/8/4N3/8/8/2R5 w - - 0 1", "c1c8", "sacrifice"),
            ("1kr5/5q2/1K6/8/4N3/8/8/2R5 w - - 0 1", "c1c8", ""),
            ("1kb4R/5q2/2K5/8/4N3/8/8/8 w - - 0 1", "h8c8", "offer")
        ] {
            let position = try XCTUnwrap(Position(fen: fen))
            let move = try XCTUnwrap(position.legalMoves().first { $0.uci == uci })
            let quality = await MoveQualityAnalyzer.shared.evaluate(position, move: move)
            XCTAssertEqual(quality?.moment, expected)
            let script = CommentaryScript(before: position, move: move, speaker: .human, quality: quality)
            if expected.isEmpty {
                XCTAssertNil(script)
            } else {
                XCTAssertEqual(script?.clipID, expected == "offer" ? "offer" : "sacrifice-rook")
                let lines = try XCTUnwrap(script?.choices)
                XCTAssertTrue(lines.allSatisfy { $0.contains("rook") })
                XCTAssertEqual(lines.allSatisfy { $0.contains("offer") }, expected == "offer")
            }
        }
    }

    func testRookProofAndMate() async throws {
        let before = try XCTUnwrap(Position(fen: "4Nr1k/6Rp/7N/8/8/8/8/K7 w - - 0 1"))
        for uci in ["g7g8", "g7g6"] {
            let play = try XCTUnwrap(before.legalMoves().first { $0.uci == uci })
            let quality = await MoveQualityAnalyzer.shared.evaluate(before, move: play)
            let script = CommentaryScript(before: before, move: play, speaker: .external, quality: quality)
            XCTAssertEqual(script?.choices.first?.contains("sacrifices the rook") == true, uci == "g7g8")
        }
        let game = try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game
        let mate = try XCTUnwrap(CommentaryScript(before: XCTUnwrap(game.position(atPly: 3)), move: game.moves[3],
                                                 speaker: .external, quality: nil))
        XCTAssertEqual(mate.priority, 5)
        XCTAssertTrue(mate.choices[0].contains("Checkmate"))
    }

    @MainActor
    func testRapidGameKeepsCaptionThenPlaysHighestPriority() throws {
        var voices: [CommentaryVoice] = []
        let commentary = Commentary(speak: { voice, _ in voices.append(voice) })
        commentary.start()
        let game = try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game
        for ply in 1...4 {
            let quality = ply == 2 ? MoveQuality(label: "Great", loss: 0) : blunder
            commentary.advance(to: ply)
            commentary.call(before: try XCTUnwrap(game.position(atPly: ply - 1)), move: game.moves[ply - 1],
                            speaker: .human, quality: quality, ply: ply)
            XCTAssertTrue(commentary.caption.contains("f3"))
        }
        XCTAssertEqual(voices.count, 1)
        try XCTUnwrap(voices.first).done()
        XCTAssertEqual(voices.count, 2)
        XCTAssertTrue(commentary.caption.contains("mate"))
        commentary.rewind(to: 3)
        XCTAssertTrue(commentary.caption.isEmpty)
        voices.last?.done()
        XCTAssertEqual(voices.count, 2)
    }

    @MainActor
    func testStaleRewindStopAndLateCompletion() throws {
        var voices: [CommentaryVoice] = []
        let commentary = Commentary(speak: { voice, _ in voices.append(voice) })
        commentary.start()
        func offer(_ ply: Int) {
            commentary.advance(to: ply)
            commentary.call(before: .start, move: move, speaker: .human,
                            quality: MoveQuality(label: "Great", loss: 0), ply: ply)
        }
        offer(1)
        offer(2)
        commentary.advance(to: 5)
        try XCTUnwrap(voices.first).done()
        XCTAssertEqual(voices.count, 1)
        offer(6)
        offer(7)
        commentary.rewind(to: 6)
        XCTAssertFalse(commentary.caption.isEmpty)
        voices.last?.done()
        XCTAssertEqual(voices.count, 2)
        offer(12)
        offer(13)
        commentary.stop()
        voices.last?.done()
        XCTAssertEqual(voices.count, 3)
        XCTAssertTrue(commentary.caption.isEmpty)
    }

    @MainActor
    func testDefaultCommentaryDeliversMateWithoutManualStart() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var calls: [String] = []
        let commentary = Commentary(defaults: defaults) { _, script in calls.append(script.clipID) }
        let game = try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game
        for ply in 1...4 {
            commentary.startIfAutomatic()
            commentary.advance(to: ply)
            commentary.call(before: try XCTUnwrap(game.position(atPly: ply - 1)), move: game.moves[ply - 1],
                            speaker: .human, quality: nil, ply: ply)
        }
        XCTAssertEqual(calls, ["mate"])
    }

    @MainActor
    func testFrequencyAndVariety() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let commentary = Commentary(defaults: defaults)
        defaults.set(false, forKey: "automaticCommentary")
        commentary.automaticChanged(permitted: true)
        commentary.resetGame()
        commentary.startIfAutomatic()
        XCTAssertFalse(commentary.enabled)
        commentary.start(speak: false)
        func offer(_ ply: Int, _ quality: MoveQuality) {
            commentary.advance(to: ply)
            commentary.call(before: .start, move: move, speaker: .human, quality: quality, ply: ply)
        }
        let swing = MoveQuality(label: "Mistake", loss: 150, moment: "swing")
        defaults.set("Highlights", forKey: "commentaryFrequency")
        offer(1, swing)
        XCTAssertTrue(commentary.caption.isEmpty)
        defaults.set("Balanced", forKey: "commentaryFrequency")
        offer(2, swing)
        let first = commentary.caption
        XCTAssertFalse(first.isEmpty)
        offer(3, swing)
        XCTAssertEqual(first, commentary.caption)
        defaults.set("More", forKey: "commentaryFrequency")
        offer(4, swing)
        XCTAssertNotEqual(first, commentary.caption)
        XCTAssertFalse(commentary.caption.isEmpty)
    }

    @MainActor
    func testGameCommitReviewAndFairPlay() async throws {
        let forbidden = GameModel(competitive: true, record: GameRecord(), human: .white, requestReply: { _ in })
        XCTAssertFalse(forbidden.permitsCommentary)
        let model = GameModel(competitive: false, record: GameRecord(), human: .white, requestReply: { _ in })
        let old = model.preferredTimeControl
        defer { model.preferredTimeControl = old }
        model.preferredTimeControl = TimeControl(minutes: 5, increment: 0)
        model.newGame(as: .white)
        XCTAssertNotNil(model.timeControl)
        XCTAssertTrue(model.permitsCommentary)
        model.newLocalGame()
        XCTAssertFalse(model.permitsCommentary)
    }
}
#endif
