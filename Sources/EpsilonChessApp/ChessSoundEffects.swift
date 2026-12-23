import AVFoundation
import Foundation
#if os(macOS)
import AppKit
#endif

/// Small, synthesized chess sounds. No downloaded or licensed audio assets are required.
@MainActor
final class ChessSoundEffects {
    enum Cue: CaseIterable, Hashable {
        case move, capture, castle, promotion, check, checkmate, timeout
    }

    static let shared = ChessSoundEffects()
    private var players: [AVAudioPlayer] = []
    private var samples: [Cue: Data] = [:]

    private init() {}

    func play(_ cue: Cue, volume: Double) {
        guard volume.isFinite, volume > 0 else { return }
        let data = samples[cue] ?? Self.sample(for: cue)
        samples[cue] = data
        // Keep short overlapping cues alive through a fast reply or premove.
        players.removeAll { !$0.isPlaying }
        if let audio = try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue) {
            audio.volume = Float(min(1, volume))
            if audio.play() {
                if players.count >= 4 { players.removeFirst().stop() }
                players.append(audio)
                return
            }
        }
        #if os(macOS)
        if let fallback = NSSound(named: .init("Tink")) {
            fallback.volume = Float(min(1, volume))
            fallback.play()
        }
        #endif
    }

    static func sample(for cue: Cue) -> Data {
        let notes: [Double]
        let duration: Double
        switch cue {
        case .move:
            notes = [520]
            duration = 0.125
        case .capture:
            notes = [390, 590]
            duration = 0.075
        case .castle:
            notes = [490, 650]
            duration = 0.075
        case .promotion:
            notes = [520, 690, 880]
            duration = 0.085
        case .check:
            notes = [740, 980]
            duration = 0.09
        case .checkmate:
            notes = [880, 660, 494, 330]
            duration = 0.14
        case .timeout:
            notes = [660, 440, 330, 220]
            duration = 0.19
        }

        return waveform(notes: notes, noteDuration: duration)
    }

    private static func waveform(notes: [Double], noteDuration: Double) -> Data {
        let sampleRate = 44_100.0
        let gap = 0.018
        let noteSamples = Int(sampleRate * noteDuration)
        let gapSamples = Int(sampleRate * gap)
        let sampleCount = notes.count * noteSamples + max(0, notes.count - 1) * gapSamples
        var pcm = Data()
        pcm.reserveCapacity(sampleCount * 2)

        for (index, frequency) in notes.enumerated() {
            for sample in 0..<noteSamples {
                let t = Double(sample) / sampleRate
                let attack = min(1.0, Double(sample) / (sampleRate * 0.008))
                let release = min(1.0, Double(noteSamples - sample) / (sampleRate * 0.025))
                let envelope = min(attack, release)
                let fundamental = sin(2 * Double.pi * frequency * t)
                let harmonic = sin(4 * Double.pi * frequency * t) * 0.16
                let value = Int16(max(-1, min(1, (fundamental + harmonic) * envelope * 0.52)) * 11_000)
                var littleEndian = value.littleEndian
                withUnsafeBytes(of: &littleEndian) { pcm.append(contentsOf: $0) }
            }
            if index < notes.count - 1 {
                pcm.append(Data(repeating: 0, count: gapSamples * 2))
            }
        }

        var wav = Data()
        wav.append(contentsOf: Array("RIFF".utf8))
        appendUInt32(UInt32(36 + pcm.count), to: &wav)
        wav.append(contentsOf: Array("WAVEfmt ".utf8))
        appendUInt32(16, to: &wav)
        appendUInt16(1, to: &wav)  // PCM
        appendUInt16(1, to: &wav)  // mono
        appendUInt32(UInt32(sampleRate), to: &wav)
        appendUInt32(UInt32(sampleRate) * 2, to: &wav)
        appendUInt16(2, to: &wav)
        appendUInt16(16, to: &wav)
        wav.append(contentsOf: Array("data".utf8))
        appendUInt32(UInt32(pcm.count), to: &wav)
        wav.append(pcm)
        return wav
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        var value = value.littleEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var value = value.littleEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }
}
