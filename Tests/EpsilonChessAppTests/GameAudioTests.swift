#if os(macOS)
import AVFoundation
import ChessCore
import XCTest
@testable import EpsilonChessApp

@MainActor
private final class TrackSpy: GameTrackPlayer {
    var volume: Float = 0
    var numberOfLoops = 0
    let onPlay: () -> Void
    let onStop: () -> Void

    init(onPlay: @escaping () -> Void, onStop: @escaping () -> Void = {}) {
        self.onPlay = onPlay
        self.onStop = onStop
    }

    func play() -> Bool {
        XCTAssertGreaterThan(volume, 0)
        onPlay()
        return true
    }

    func stop() { onStop() }
}

@MainActor
func playbackSpy(_ record: @escaping @MainActor (GameTrack) -> Void) -> GameAudio {
    let audio = GameAudio(defaults: UserDefaults(suiteName: UUID().uuidString)!) { track, url in
        XCTAssertEqual(url.lastPathComponent, track.rawValue + ".wav")
        return TrackSpy(onPlay: { record(track) })
    }
    audio.gameVisible = true
    return audio
}

final class GameAudioTests: XCTestCase {
    @MainActor
    func testMoveSamplesDecode() throws {
        for cue in ChessSoundEffects.Cue.allCases {
            let data = ChessSoundEffects.sample(for: cue)
            let player = try AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue)
            XCTAssertGreaterThan(player.duration, 0.1)
            XCTAssertTrue(data.dropFirst(44).contains { $0 != 0 })
        }
    }

    @MainActor
    func testSoundPreferencesAndRestore() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.soundsEnabled)
        XCTAssertEqual(settings.moveVolume, 0.8)
        XCTAssertTrue(Commentary(defaults: defaults).automatic)
        settings.soundsEnabled = false
        settings.moveVolume = 0.25
        defaults.set(false, forKey: "automaticCommentary")
        let audio = GameAudio(defaults: defaults)
        audio.preferences.muted = true
        let saved = AppSettings(defaults: defaults)
        XCTAssertFalse(saved.soundsEnabled)
        XCTAssertEqual(saved.moveVolume, 0.25)
        XCTAssertFalse(Commentary(defaults: defaults).automatic)
        saved.restoreDefaults()
        XCTAssertTrue(saved.soundsEnabled)
        XCTAssertEqual(saved.moveVolume, 0.8)
        XCTAssertTrue(Commentary(defaults: defaults).automatic)
        XCTAssertEqual(GameAudio(defaults: defaults).preferences, GameAudioPreferences())
    }

    func testLegendAndCalibration() {
        XCTAssertEqual(
            MoveLegend.entries.map { MoveQuality.symbol(for: $0.label) },
            ["▤", "!!", "!", "★", "✓✓", "✓", "?!", "?", "??"])
        XCTAssertTrue(MoveLegend.accuracyNote(nil).contains("unavailable"))
        let stale = AccuracyCalibration(
            status: "calibrated", expectedScoreSlopePerCP: 0.004,
            engineSourceRevision: "wrong-revision")
        XCTAssertTrue(MoveLegend.accuracyNote(stale).contains("unavailable"))
        for entry in MoveLegend.entries where !["Brilliant", "Blunder"].contains(entry.label) {
            XCTAssertNil(GameTrack(classification: entry.label))
        }
        XCTAssertNil(GameTrack(classification: "Unrated"))
    }

    func testNativeReactions() async throws {
        let position = try XCTUnwrap(Position(fen: "5r1k/6pp/7N/3Q4/8/8/8/K7 w - - 0 1"))
        var history = ReactionHistory()
        for (uci, expected) in [("d5g8", GameTrack.applause), ("d5f7", GameTrack.laugh)] {
            let move = try XCTUnwrap(position.legalMoves().first { $0.uci == uci })
            let ticket = try XCTUnwrap(history.commit(position: position.fen, move: uci))
            let result = await MoveQualityAnalyzer.shared.evaluate(position, move: move)
            let label = try XCTUnwrap(result?.label)
            XCTAssertEqual(
                history.consume(
                    ticket: ticket, classification: label,
                    competitive: false, reviewing: false), expected)
        }
    }

    @MainActor
    func testCommentaryAndReactionsAcrossReviewAndGameReplacement() async throws {
        let settings = AppSettings.shared
        let saved = (settings.liveQuality, settings.soundsEnabled, settings.learnOpeningMoves)
        defer { (settings.liveQuality, settings.soundsEnabled, settings.learnOpeningMoves) = saved }
        settings.liveQuality = true
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false

        let fixture = try PGNImporter.importGame(
            """
            [SetUp "1"]
            [FEN "5r1k/6pp/7N/3Q4/8/8/8/K7 w - - 0 1"]

            *
            """)
        let move = try XCTUnwrap(fixture.game.current.legalMoves().first { $0.uci == "d5g8" })
        let model = GameModel(
            competitive: false, record: GameRecord(start: fixture.game.start), human: .white,
            requestReply: { finish in finish(nil) })
        var cues: [GameTrack] = []
        model.reactionAudio = playbackSpy { cues.append($0) }
        model.commentary.start(speak: false)
        model.play(move)
        XCTAssertTrue(model.commentary.caption.isEmpty)

        // Enter and exit review before yielding the main actor to the classifier.
        model.reviewMove(0)
        XCTAssertTrue(model.commentary.caption.isEmpty)
        XCTAssertFalse(model.permitsCommentary)
        model.reviewMove(nil)
        try await waitForBrilliant(model)
        XCTAssertTrue(cues.isEmpty)

        model.loadImportedGame(fixture)
        XCTAssertFalse(model.commentary.enabled)
        XCTAssertTrue(model.qualities.isEmpty)
        model.commentary.start(speak: false)
        model.play(move)
        try await waitForBrilliant(model)
        XCTAssertTrue(model.commentary.caption.contains("sacrifices the queen"))
        XCTAssertEqual(cues, [.applause])

        let competitive = GameModel(
            competitive: true, record: GameRecord(start: fixture.game.start), human: .white,
            requestReply: { finish in finish(nil) })
        competitive.reactionAudio = playbackSpy { _ in XCTFail("Competitive reaction") }
        competitive.commentary.start()
        competitive.play(move)
        XCTAssertEqual(competitive.record.moves.count, 1)
        XCTAssertFalse(competitive.permitsCommentary)
        XCTAssertTrue(competitive.commentary.caption.isEmpty)
        XCTAssertTrue(competitive.qualities.isEmpty)
    }

    @MainActor
    private func waitForBrilliant(_ model: GameModel) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while model.displayedQuality == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.displayedQuality?.label, "Brilliant")
    }

    @MainActor
    func testImmediateReplyDoesNotSwallowBrilliant() async throws {
        let settings = AppSettings.shared
        let saved = (settings.liveQuality, settings.learnOpeningMoves)
        defer { (settings.liveQuality, settings.learnOpeningMoves) = saved }
        settings.liveQuality = true
        settings.learnOpeningMoves = false
        let start = try XCTUnwrap(Position(fen: "5r1k/6pp/7N/3Q4/8/8/8/K7 w - - 0 1"))
        let move = try XCTUnwrap(start.legalMoves().first { $0.uci == "d5g8" })
        var game = GameRecord(start: start)
        XCTAssertTrue(game.play(move))
        let reply = try XCTUnwrap(game.current.legalMoves().first)
        let decision = Decision(
            move: reply, san: game.current.san(reply), source: .defense,
            summary: "", notes: [], line: "", evaluation: nil)
        let model = GameModel(
            competitive: false, record: GameRecord(start: start), human: .white,
            requestReply: { finish in finish(decision) })
        model.commentary.stop()
        var cues: [GameTrack] = []
        let audio = playbackSpy { cues.append($0) }
        model.reactionAudio = audio
        model.play(move)
        XCTAssertEqual(model.record.moves.count, 2)
        let deadline = ContinuousClock.now + .seconds(5)
        while model.qualities[1] == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(cues.filter { $0 == .applause }.count, 1)
    }

    @MainActor
    func testReplacingGameStopsBothActiveReactionsButLeavesMusicAlone() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var active: Set<GameTrack> = []
        let audio = GameAudio(defaults: defaults) { track, _ in
            TrackSpy(onPlay: { active.insert(track) }, onStop: { active.remove(track) })
        }
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        model.reactionAudio = audio
        audio.preferences.music = true
        audio.musicActive = true
        audio.gameVisible = true
        audio.react(.laugh)
        audio.react(.applause)
        XCTAssertEqual(active, [.music, .laugh, .applause])
        model.loadImportedGame(try PGNImporter.importGame("1. e4 e5 *"))
        XCTAssertEqual(active, [.music])
        audio.react(.laugh)
        XCTAssertTrue(active.contains(.laugh))
        model.newLocalGame()
        XCTAssertEqual(active, [.music])
        audio.preferences.muted = true
        XCTAssertTrue(active.isEmpty)
    }

    @MainActor
    func testStalemateBlunderReachesPlaybackAfterMusicStops() async throws {
        let settings = AppSettings.shared
        let saved = (settings.liveQuality, settings.learnOpeningMoves)
        defer { (settings.liveQuality, settings.learnOpeningMoves) = saved }
        settings.liveQuality = true
        settings.learnOpeningMoves = false
        // Qb7 mates, but Qb6 leaves Black with no legal move and no check.
        let start = try XCTUnwrap(Position(fen: "k7/8/2K5/1Q6/8/8/8/8 w - - 0 1"))
        let move = try XCTUnwrap(start.legalMoves().first { $0.uci == "b5b6" })
        let model = GameModel(
            competitive: false, record: GameRecord(start: start), human: .white,
            requestReply: { _ in XCTFail("No reply to stalemate") })
        model.commentary.stop()
        var cues: [GameTrack] = []
        let audio = playbackSpy { cues.append($0) }
        audio.preferences.music = false
        audio.musicActive = true
        model.reactionAudio = audio
        model.play(move)
        XCTAssertNotNil(model.result)
        audio.musicActive = model.result == nil
        let deadline = ContinuousClock.now + .seconds(5)
        while model.qualities[1] == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.qualities[1]?.label, "Blunder")
        XCTAssertEqual(cues, [.laugh])
    }

    func testUndoBeforeEvaluationAndIdenticalReplay() throws {
        for label in ["Blunder", "Brilliant"] {
            var history = ReactionHistory()
            let delayed = try XCTUnwrap(history.commit(position: "start", move: "a"))
            history.cancel()  // Undo before the classifier returns.
            XCTAssertNil(history.commit(position: "start", move: "a"))
            XCTAssertNil(history.consume(ticket: delayed, classification: label, competitive: false, reviewing: false))

            let alternative = try XCTUnwrap(history.commit(position: "start", move: "b"))
            XCTAssertNil(history.consume(ticket: delayed, classification: label, competitive: false, reviewing: false))
            XCTAssertEqual(
                history.consume(ticket: alternative, classification: label, competitive: false, reviewing: false),
                label == "Brilliant" ? .applause : .laugh)
            XCTAssertNil(
                history.consume(ticket: alternative, classification: label, competitive: false, reviewing: false))
            XCTAssertNil(history.commit(position: "start", move: "b"))
        }
    }

    func testRapidReplyPreservesFirstCueAndNewGameResetsHistory() throws {
        var history = ReactionHistory()
        let first = try XCTUnwrap(history.commit(position: "start", move: "a"))
        let later = try XCTUnwrap(history.commit(position: "other", move: "a"))
        XCTAssertNil(history.commit(position: "start", move: "a"))
        XCTAssertEqual(
            history.consume(ticket: later, classification: "Blunder", competitive: false, reviewing: false), .laugh)
        XCTAssertEqual(
            history.consume(ticket: first, classification: "Brilliant", competitive: false, reviewing: false), .applause
        )

        history = ReactionHistory()
        let fresh = try XCTUnwrap(history.commit(position: "start", move: "a"))
        XCTAssertNil(history.consume(ticket: first, classification: "Brilliant", competitive: false, reviewing: false))
        XCTAssertEqual(
            history.consume(ticket: fresh, classification: "Brilliant", competitive: false, reviewing: false),
            .applause)
    }

    func testCancelledOrUnratedFirstAttemptCannotReactLater() throws {
        var history = ReactionHistory()
        let cancelled = try XCTUnwrap(history.commit(position: "start", move: "a"))
        history.cancel()
        XCTAssertNil(
            history.consume(ticket: cancelled, classification: "Blunder", competitive: false, reviewing: false))
        XCTAssertNil(history.commit(position: "start", move: "a"))

        let unrated = try XCTUnwrap(history.commit(position: "start", move: "b"))
        XCTAssertNil(history.consume(ticket: unrated, classification: "Unrated", competitive: false, reviewing: false))
        XCTAssertNil(history.commit(position: "start", move: "b"))
    }

    func testRefreshAndFairPlay() throws {
        var history = ReactionHistory()
        XCTAssertNil(history.consume(ticket: UUID(), classification: "Blunder", competitive: false, reviewing: false))
        for (competitive, reviewing) in [(true, false), (false, true)] {
            history = ReactionHistory()
            let ticket = try XCTUnwrap(history.commit(position: "start", move: "a"))
            XCTAssertNil(
                history.consume(
                    ticket: ticket, classification: "Blunder",
                    competitive: competitive, reviewing: reviewing))
            XCTAssertNil(
                history.consume(ticket: ticket, classification: "Blunder", competitive: false, reviewing: false))
            XCTAssertNil(history.commit(position: "start", move: "a"))
        }
    }

    @MainActor
    func testReactionDefaultsAndPersistence() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let audio = GameAudio(defaults: defaults)
        XCTAssertGreaterThan(audio.preferences.level(for: .music), 0)
        audio.preferences.music = false
        XCTAssertFalse(GameAudio(defaults: defaults).preferences.music)
        XCTAssertGreaterThan(audio.preferences.level(for: .laugh), 0)
        XCTAssertGreaterThan(audio.preferences.level(for: .applause), 0)
        audio.preferences.applause = false
        XCTAssertFalse(GameAudio(defaults: defaults).preferences.applause)
        audio.preferences.laugh = true
        audio.preferences.volume = 0.25
        XCTAssertEqual(audio.preferences.level(for: .laugh), 0.25)
        XCTAssertEqual(audio.preferences.level(for: .applause), 0)
        XCTAssertEqual(audio.preferences.level(for: .music), 0)
        audio.preferences.music = true
        audio.preferences.applause = true
        // Game over stops the soundtrack while the classifier finishes.
        audio.gameVisible = true
        audio.musicActive = false
        XCTAssertFalse(audio.canPlay(.music))
        XCTAssertTrue(audio.canPlay(.applause))
        audio.gameVisible = false
        XCTAssertFalse(audio.canPlay(.applause))
        audio.preferences.muted = true
        let restored = GameAudio(defaults: defaults)
        XCTAssertEqual(restored.preferences, audio.preferences)
        for track in GameTrack.allCases { XCTAssertEqual(restored.preferences.level(for: track), 0) }
    }

    func testBundledAudioDecodes() throws {
        for track in GameTrack.allCases {
            let player = try AVAudioPlayer(contentsOf: XCTUnwrap(track.url))
            XCTAssertEqual(player.numberOfChannels, 1)
            if track == .music {
                XCTAssertEqual(player.duration, 32, accuracy: 0.001)
            } else {
                XCTAssertTrue((1...3).contains(player.duration))
            }
        }
    }
}
#endif
