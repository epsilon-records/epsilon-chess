#if os(macOS)
import AVFoundation
import XCTest
@testable import EpsilonChessApp

final class CommentarySamples: XCTestCase {
    func testPacingScalesWithMomentAndLeavesBreathingRoom() {
        let quiet = CommentaryVoice.utterance("An interesting pin.", priority: 1)
        let mate = CommentaryVoice.utterance("Checkmate!", priority: 5)
        XCTAssertLessThan(quiet.rate, mate.rate)
        XCTAssertLessThan(quiet.pitchMultiplier, mate.pitchMultiplier)
        XCTAssertLessThan(quiet.volume, mate.volume)
        XCTAssertLessThan(quiet.preUtteranceDelay, mate.preUtteranceDelay)
        XCTAssertLessThan(quiet.postUtteranceDelay, mate.postUtteranceDelay)
        XCTAssertGreaterThan(quiet.postUtteranceDelay, 0)
    }

    // The existing window-capture artifact includes everything in game-window.
    func testRenderOfflineSamples() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GITHUB_EVENT_NAME"] == "pull_request",
              let temp = environment["RUNNER_TEMP"] else { return }
        let directory = URL(fileURLWithPath: temp).appendingPathComponent("game-window")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let synth = AVSpeechSynthesizer()
        for (priority, line) in [(1, "En passant! White takes the pawn in passing."),
                                 (4, "Wait… White sacrifices the rook!"),
                                 (5, "Checkmate! Black wins it on h4!")] {
            let url = directory.appendingPathComponent("commentary-\(priority).wav")
            let finished = XCTestExpectation(description: "Offline audio rendered")
            var file: AVAudioFile?
            synth.write(CommentaryVoice.utterance(line, priority: priority)) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    file = nil
                    finished.fulfill()
                    return
                }
                if file == nil {
                    file = try? AVAudioFile(forWriting: url, settings: pcm.format.settings)
                }
                try? file?.write(from: pcm)
            }
            guard XCTWaiter.wait(for: [finished], timeout: 10) == .completed,
                  let sample = try? AVAudioFile(forReading: url), sample.length > 0 else {
                throw XCTSkip("No working offline synthesizer on this runner")
            }
        }
    }
}
#endif
