#if os(macOS)
import AVFoundation
import ChessCore

/// Each delegate belongs to just one line, including callbacks arriving after Stop.
final class CommentaryVoice: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    var usesLevyClip: Bool { player != nil }
    let done: @MainActor () -> Void
    private var synth: AVSpeechSynthesizer?

    init(done: @escaping @MainActor () -> Void) { self.done = done }

    static let voice = AVSpeechSynthesisVoice.speechVoices()
        .filter {
            $0.language.hasPrefix("en-") && !$0.voiceTraits.contains(.isNoveltyVoice)
                && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        .max { ($0.quality.rawValue, $0.language == "en-US" ? 1 : 0)
             < ($1.quality.rawValue, $1.language == "en-US" ? 1 : 0) }
        ?? AVSpeechSynthesisVoice(language: "en-US")

    static func utterance(_ line: String, priority: Int) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: line)
        let energy = Float(priority - 1) / 4
        u.voice = voice
        u.rate = AVSpeechUtteranceDefaultSpeechRate * (0.94 + 0.15 * energy)
        u.pitchMultiplier = 1 + 0.18 * energy
        u.volume = 0.78 + 0.22 * energy
        u.preUtteranceDelay = 0.12 + Double(energy) * 0.16
        u.postUtteranceDelay = 0.25 + Double(energy) * 0.2
        return u
    }

    func speak(_ script: CommentaryScript) {
        play(clipID: script.clipID, fallback: script.choices[0], priority: script.priority)
    }

    func preview() {
        play(clipID: "sacrifice-rook", fallback: "And there goes the rook! A rook sacrifice!", priority: 4)
    }

    private func play(clipID: String, fallback: String, priority: Int) {
        if let url = CoreResources.url(for: "levy-\(clipID)", extension: "mp3"),
           let clip = try? AVAudioPlayer(contentsOf: url) {
            clip.delegate = self
            player = clip
            if clip.play() { return }
            clip.delegate = nil
            player = nil
        }
        let synth = AVSpeechSynthesizer()
        self.synth = synth
        synth.delegate = self
        synth.speak(Self.utterance(fallback, priority: priority))
    }

    func stop() {
        player?.delegate = nil
        player?.stop()
        player = nil
        synth?.stopSpeaking(at: .immediate)
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in done() }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in done() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in done() }
    }
}
#endif
