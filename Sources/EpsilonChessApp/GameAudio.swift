#if os(macOS)
import AVFoundation
import ChessCore
import SwiftUI

enum GameTrack: String, CaseIterable {
    case music = "quiet-files"
    case laugh, applause

    init?(classification: String) {
        switch classification {
        case "Brilliant": self = .applause
        case "Blunder": self = .laugh
        default: return nil
        }
    }

    var url: URL? { CoreResources.url(for: rawValue, extension: "wav") }
}

/// Only a commit can arm a reaction. Keep consumed positions across takebacks.
struct ReactionHistory {
    private var pending: UUID?
    private var played = Set<String>()

    mutating func arm(_ ticket: UUID) { pending = ticket }
    mutating func cancel() { pending = nil }

    mutating func consume(ticket: UUID, position: String, move: String, classification: String,
                          competitive: Bool, reviewing: Bool) -> GameTrack? {
        guard pending == ticket else { return nil }
        pending = nil
        guard !competitive, !reviewing, let track = GameTrack(classification: classification),
              played.insert(position + "|" + move).inserted else { return nil }
        return track
    }
}

struct GameAudioPreferences: Codable, Equatable {
    var music = false
    var laugh = false
    var applause = false
    var muted = false
    var volume = 0.4

    func level(for track: GameTrack) -> Float {
        guard !muted, volume.isFinite else { return 0 }
        let level = Float(min(1, max(0, volume)))
        switch track {
        case .music: return music ? level * 0.45 : 0
        case .laugh: return laugh ? level : 0
        case .applause: return applause ? level : 0
        }
    }
}

@MainActor @Observable
final class GameAudio {
    static let shared = GameAudio()
    private static let key = "gameAudio.v1"
    private let defaults: UserDefaults
    @ObservationIgnored private var players: [GameTrack: AVAudioPlayer] = [:]
    var preferences: GameAudioPreferences {
        didSet {
            defaults.set(try? JSONEncoder().encode(preferences), forKey: Self.key)
            update()
        }
    }
    var gameVisible = false { didSet { update() } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferences = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode(GameAudioPreferences.self, from: $0)
        } ?? GameAudioPreferences()
    }

    func react(_ track: GameTrack) {
        guard track != .music, gameVisible, preferences.level(for: track) > 0 else { return }
        players[.laugh]?.stop()
        players[.applause]?.stop()
        play(track)
    }

    private func update() {
        for track in GameTrack.allCases {
            let level = preferences.level(for: track)
            if !gameVisible || level == 0 {
                players.removeValue(forKey: track)?.stop()
            } else if let player = players[track] {
                player.volume = level
            } else if track == .music {
                play(track)
            }
        }
    }

    private func play(_ track: GameTrack) {
        guard let url = track.url, let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.volume = preferences.level(for: track)
        player.numberOfLoops = track == .music ? -1 : 0
        if player.play() { players[track] = player }
    }
}

@MainActor
struct GameAudioControls: View {
    @Bindable private var audio = GameAudio.shared

    var body: some View {
        Section("Soundtrack and reactions") {
            Toggle("Play Quiet Files during games", isOn: $audio.preferences.music)
            Toggle("Laugh on Blunder (??)", isOn: $audio.preferences.laugh)
            Toggle("Applaud Brilliant (!!)", isOn: $audio.preferences.applause)
            Slider(value: $audio.preferences.volume, in: 0...1) { Text("Music and reaction volume") }
            Toggle("Mute music and reactions", isOn: $audio.preferences.muted)
            Text("Reactions require live move evaluations and only play for new moves in casual games. Move sound effects are separate.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
#endif
