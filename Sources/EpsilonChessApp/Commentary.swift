import ChessCore

enum MoveSpeaker {
    case human, external, epsilon(Decision)
}

#if os(macOS)
import Foundation
import Observation

enum CommentaryFrequency: String, CaseIterable {
    case highlights = "Highlights", balanced = "Balanced", more = "More"
    var spacing: Int {
        switch self {
        case .highlights: return 6
        case .balanced: return 4
        case .more: return 2
        }
    }
}

@MainActor
@Observable
final class Commentary {
    private struct Line {
        let id = UUID()
        let ply: Int
        let script: CommentaryScript
    }

    private(set) var enabled = false
    private(set) var caption = ""
    private(set) var status = ""
    private(set) var generation = UUID()
    private var stopped = false
    private var localVoice = false
    private var latest = 0
    private var last = 0
    private var variant = 0
    private var current: Line?
    private var waiting: Line?
    @ObservationIgnored private var cloud: CommentaryCloud?
    @ObservationIgnored private(set) var pending: Task<Void, Never>?
    @ObservationIgnored private var voice: CommentaryVoice?
    private let defaults: UserDefaults
    private let play: (CommentaryVoice, Data) throws -> Void
    private let speak: (CommentaryVoice, CommentaryScript) -> Void

    init(defaults: UserDefaults = .standard,
         play: @escaping (CommentaryVoice, Data) throws -> Void = { try $0.play($1) },
         speak: @escaping (CommentaryVoice, CommentaryScript) -> Void = { $0.speak($1) }) {
        self.defaults = defaults
        self.speak = speak
        self.play = play
    }

    var modeLabel: String {
        guard enabled else { return "Commentary off" }
        if cloud != nil { return "Paid cloud voice" }
        return localVoice ? "Offline voice" : "Captions only"
    }

    var needsChoice: Bool { defaults.object(forKey: "automaticCommentary") == nil }

    func chooseAutomatic(_ on: Bool) {
        defaults.set(on, forKey: "automaticCommentary")
        if on { start() } else { stop() }
    }

    func startIfAutomatic() {
        guard !enabled, !stopped, defaults.bool(forKey: "automaticCommentary") else { return }
        start()
    }

    func resetGame() {
        stop()
        stopped = false
        latest = 0
    }

    func start(_ service: CommentaryCloud? = nil, speak: Bool = true) {
        generation = UUID()
        // A mode change revokes the old provider before any waiting line starts.
        // Leave the displayed caption and an already playing line alone.
        stopped = false
        localVoice = service == nil && speak
        cloud = service
        enabled = true
        status = modeLabel
        cancelPreparation()
    }

    private func cancelPreparation() {
        guard let pending, let current else { return }
        pending.cancel()
        finish(current.id)
    }

    func review() {
        generation = UUID()
        waiting = nil
        cancelPreparation()
        caption = ""
    }

    func rewind(to ply: Int) {
        latest = ply
        if let waiting, waiting.ply > ply { self.waiting = nil }
        if last > ply { cancelPlayback() }
    }

    private func cancelPlayback() {
        current = nil
        waiting = nil
        last = 0
        pending?.cancel()
        pending = nil
        voice?.stop()
        voice = nil
        caption = ""
        status = modeLabel
    }

    func stop() {
        generation = UUID()
        cancelPlayback()
        stopped = true
        localVoice = false
        enabled = false
        cloud = nil
        status = ""
    }

    func advance(to ply: Int) {
        latest = ply
        if let waiting, ply - waiting.ply > 2 { self.waiting = nil }
        if ply - last > 2 {
            cancelPreparation()
            if current == nil && ply - last > 2 { caption = "" }
        }
    }

    func call(before: Position, move: Move, speaker: MoveSpeaker, quality: MoveQuality?, ply: Int) {
        guard enabled, ply > last, (0...2).contains(latest - ply),
              let script = CommentaryScript(before: before, move: move, speaker: speaker,
                                            quality: quality, variant: variant) else { return }
        let frequency = defaults.string(forKey: "commentaryFrequency").flatMap(CommentaryFrequency.init)
            ?? .balanced
        guard frequency != .highlights || script.priority >= 3 else { return }
        guard last == 0 || ply - last >= frequency.spacing || script.priority >= 4 else { return }
        if current != nil {
            if let waiting, (waiting.script.priority, waiting.ply) >= (script.priority, ply) { return }
            waiting = Line(ply: ply, script: script)
            // A mate can supersede an unspoken request, never playing audio.
            if script.priority == 5 { cancelPreparation() }
        } else {
            deliver(Line(ply: ply, script: script))
        }
    }

    private func finish(_ id: UUID) {
        guard current?.id == id else { return }
        voice = nil
        pending = nil
        current = nil
        if cloud != nil { status = modeLabel }
        if let waiting {
            self.waiting = nil
            deliver(waiting)
        } else if latest - last > 2 {
            caption = ""
        }
    }

    private func deliver(_ line: Line) {
        last = line.ply
        variant += 1
        caption = line.script.choices[0]
        guard localVoice || cloud != nil else { return }
        current = line
        let voice = CommentaryVoice { [weak self] in self?.finish(line.id) }
        self.voice = voice
        guard let cloud else {
            speak(voice, line.script)
            return
        }
        let session = generation
        status = "Preparing voice…"
        pending = Task { [weak self] in
            do {
                if line.script.priority < 5 { try await Task.sleep(for: .milliseconds(350)) }
                try Task.checkCancellation()
                let (text, audio) = try await cloud.render(line.script)
                try Task.checkCancellation()
                guard let self, self.current?.id == line.id, self.generation == session else { return }
                try self.play(voice, audio)
                self.pending = nil
                self.status = self.modeLabel
                self.caption = text
            } catch {
                guard !Task.isCancelled, let self, self.current?.id == line.id,
                      self.generation == session else { return }
                self.cloud = nil
                self.status = "Voice unavailable · local captions only"
                self.finish(line.id)
            }
        }
    }
}
#endif
