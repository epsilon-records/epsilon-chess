#if os(macOS)
import AVFoundation
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class GameAudioTests: XCTestCase {
    func testLegendAndCalibration() {
        XCTAssertEqual(MoveLegend.entries.map { MoveQuality.symbol(for: $0.label) },
                       ["▤", "!!", "!", "★", "✓✓", "✓", "?!", "?", "??"])
        XCTAssertTrue(MoveLegend.accuracyNote(nil).contains("unavailable"))
        let stale = AccuracyCalibration(status: "calibrated", expectedScoreSlopePerCP: 0.004,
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
            XCTAssertEqual(history.consume(ticket: ticket, classification: label,
                                           competitive: false, reviewing: false), expected)
        }
    }

    func testUndoBeforeEvaluationAndIdenticalReplay() throws {
        for label in ["Blunder", "Brilliant"] {
            var history = ReactionHistory()
            let delayed = try XCTUnwrap(history.commit(position: "start", move: "a"))
            history.cancel() // Undo before the classifier returns.
            XCTAssertNil(history.commit(position: "start", move: "a"))
            XCTAssertNil(history.consume(ticket: delayed, classification: label, competitive: false, reviewing: false))

            let alternative = try XCTUnwrap(history.commit(position: "start", move: "b"))
            XCTAssertNil(history.consume(ticket: delayed, classification: label, competitive: false, reviewing: false))
            XCTAssertEqual(history.consume(ticket: alternative, classification: label, competitive: false, reviewing: false),
                           label == "Brilliant" ? .applause : .laugh)
            XCTAssertNil(history.consume(ticket: alternative, classification: label, competitive: false, reviewing: false))
            XCTAssertNil(history.commit(position: "start", move: "b"))
        }
    }

    func testReplaySupersedesPendingMoveAndNewGameResetsHistory() throws {
        var history = ReactionHistory()
        let first = try XCTUnwrap(history.commit(position: "start", move: "a"))
        let later = try XCTUnwrap(history.commit(position: "other", move: "a"))
        XCTAssertNil(history.commit(position: "start", move: "a"))
        XCTAssertNil(history.consume(ticket: later, classification: "Blunder", competitive: false, reviewing: false))

        history = ReactionHistory()
        let fresh = try XCTUnwrap(history.commit(position: "start", move: "a"))
        XCTAssertNil(history.consume(ticket: first, classification: "Brilliant", competitive: false, reviewing: false))
        XCTAssertEqual(history.consume(ticket: fresh, classification: "Brilliant", competitive: false, reviewing: false),
                       .applause)
    }

    func testCancelledOrUnratedFirstAttemptCannotReactLater() throws {
        var history = ReactionHistory()
        let cancelled = try XCTUnwrap(history.commit(position: "start", move: "a"))
        history.cancel()
        XCTAssertNil(history.consume(ticket: cancelled, classification: "Blunder", competitive: false, reviewing: false))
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
            XCTAssertNil(history.consume(ticket: ticket, classification: "Blunder",
                                         competitive: competitive, reviewing: reviewing))
            XCTAssertNil(history.consume(ticket: ticket, classification: "Blunder", competitive: false, reviewing: false))
            XCTAssertNil(history.commit(position: "start", move: "a"))
        }
    }

    @MainActor
    func testAudioOptInAndPersistence() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let audio = GameAudio(defaults: defaults)
        for track in GameTrack.allCases { XCTAssertEqual(audio.preferences.level(for: track), 0) }
        audio.preferences.laugh = true
        audio.preferences.volume = 0.25
        XCTAssertEqual(audio.preferences.level(for: .laugh), 0.25)
        XCTAssertEqual(audio.preferences.level(for: .applause), 0)
        XCTAssertEqual(audio.preferences.level(for: .music), 0)
        audio.preferences.music = true
        audio.preferences.applause = true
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
