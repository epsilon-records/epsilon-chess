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
            let result = await MoveQualityAnalyzer.shared.evaluate(position, move: move)
            let label = try XCTUnwrap(result?.label)
            let ticket = UUID()
            history.arm(ticket)
            XCTAssertEqual(history.consume(ticket: ticket, position: position.fen, move: uci,
                                           classification: label, competitive: false, reviewing: false), expected)
        }
    }

    func testReplaysRefreshAndFairPlay() {
        var history = ReactionHistory()
        let ticket = UUID()
        func consume(_ id: UUID, competitive: Bool = false, reviewing: Bool = false) -> GameTrack? {
            history.consume(ticket: id, position: "start", move: "move", classification: "Blunder",
                            competitive: competitive, reviewing: reviewing)
        }
        XCTAssertNil(consume(ticket))
        history.arm(ticket)
        XCTAssertNil(consume(ticket, competitive: true))
        history.arm(ticket)
        XCTAssertNil(consume(ticket, reviewing: true))
        history.arm(ticket)
        history.cancel()
        XCTAssertNil(consume(ticket))
        history.arm(ticket)
        XCTAssertNil(consume(UUID()))
        XCTAssertEqual(consume(ticket), .laugh)
        XCTAssertNil(consume(ticket))
        let replay = UUID()
        history.arm(replay)
        XCTAssertNil(consume(replay))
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
