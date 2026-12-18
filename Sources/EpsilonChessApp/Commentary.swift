import ChessCore

enum MoveSpeaker {
    case human, external, epsilon(Decision)
}

#if os(macOS)
import AVFoundation
import Foundation
import Observation

/// Build the entire vocabulary locally. No provider text, UCI output, history,
/// hints, speculative lines or evaluations can reach the player.
struct CommentaryScript {
    let choices: [String]

    init?(before: Position, move: Move, speaker: MoveSpeaker) {
        guard before.legalMoves().contains(move), let piece = before.board[move.from] else { return nil }
        let san = before.san(move)
        let actor: String
        var why = ""
        var detail = ""
        switch speaker {
        case .human: actor = "The human player"
        case .external: actor = "The computer"
        case .epsilon(let decision):
            guard decision.move == move, decision.san == san else { return nil }
            actor = decision.source == .neural ? "Epsilon Neural" : "Epsilon"
            if let reason = Self.reason(decision.source) {
                why = " " + reason
                if let note = decision.notes.first(where: { $0.decisive }) {
                    detail = " The deciding Procedure step was \(note.step.title.lowercased())."
                }
            }
        }

        let action: String
        if move.isCastle {
            action = move.to > move.from ? "castles kingside" : "castles queenside"
        } else {
            let capture = move.isEnPassant || before.board[move.to] != nil
            let verb = capture ? "captures with" : "moves"
            action = "\(verb) \(piece.label) from \(Sq.name(move.from)) to \(Sq.name(move.to))"
                + (move.isEnPassant ? " en passant" : "")
                + (move.promotion.map { " and promotes to a \($0.name)" } ?? "")
        }
        let check = san.hasSuffix("#") ? " Checkmate!" : san.hasSuffix("+") ? " Check!" : ""
        let call = "\(actor) \(action)!\(check)"
        let spotlight: String
        if before.isInCheck {
            spotlight = "\(before.sideToMove.name) was in check! "
        } else if let taken = before.board[move.to], taken.color != piece.color {
            spotlight = "There goes \(taken.label)! "
        } else {
            spotlight = "Eyes on \(Sq.name(move.to))! "
        }
        choices = [call + why, spotlight + call + why,
                   "And here we go! " + call + why + detail]
    }

    private static func reason(_ source: DecisionSource) -> String? {
        switch source {
        case .neural: return nil
        case .book: return "That choice came straight from the opening book."
        case .fork: return "Epsilon spotted a fork, attacking two targets at once!"
        case .pin: return "Epsilon chose this for the pin."
        case .skewer: return "Epsilon spotted a skewer!"
        case .attack: return "Epsilon chose to go on the attack."
        case .defense: return "Epsilon chose to meet a threat."
        case .quiet: return "Epsilon picked a quiet move to improve its position."
        case .damageControl: return "Epsilon was looking to limit its losses."
        case .combination: return "Epsilon found a combination in its search."
        case .stalemate: return "Epsilon chose a draw by stalemate."
        case .checkmate: return "Epsilon found the finish."
        }
    }
}

@MainActor
@Observable
final class Commentary {
    private(set) var enabled = false
    private(set) var caption = ""
    private(set) var status = ""
    @ObservationIgnored private var cloud: CommentaryCloud?
    @ObservationIgnored private(set) var pending: Task<Void, Never>?
    @ObservationIgnored private var player: AVAudioPlayer?

    @ObservationIgnored private lazy var synthesizer = AVSpeechSynthesizer()
    private var stopped = false
    private var localVoice = false

    var modeLabel: String {
        guard enabled else { return "Commentary off" }
        if cloud != nil { return "Paid cloud voice" }
        return localVoice ? "Offline voice" : "Captions only"
    }

    static var automatic: Bool {
        UserDefaults.standard.object(forKey: "automaticCommentary") as? Bool ?? true
    }

    func startIfAutomatic() {
        guard !enabled, !stopped, Self.automatic else { return }
        start()
    }

    func resetGame() {
        stop()
        stopped = false
    }

    func start(_ service: CommentaryCloud? = nil, speak: Bool = true) {
        stop()
        stopped = false
        localVoice = service == nil && speak
        cloud = service
        enabled = true
        status = service != nil ? "Cloud voice on" : (speak ? "Offline voice" : "Local captions")
    }

    func invalidate(keepSpeech: Bool = false) {
        if !keepSpeech && localVoice { synthesizer.stopSpeaking(at: .immediate) }
        pending?.cancel()
        pending = nil
        player?.stop()
        player = nil
        caption = ""
        if cloud != nil { status = "Cloud voice on" }
    }

    func stop() {
        invalidate()
        stopped = true
        localVoice = false
        enabled = false
        cloud = nil
        status = ""
    }

    func call(before: Position, move: Move, speaker: MoveSpeaker) {
        invalidate(keepSpeech: true)
        guard enabled, let script = CommentaryScript(before: before, move: move, speaker: speaker) else { return }
        caption = script.choices[0]
        if localVoice {
            let utterance = AVSpeechUtterance(string: caption)
            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            synthesizer.speak(utterance)
            return
        }
        guard let cloud else { return }
        status = "Preparing voice…"
        pending = Task { [weak self] in
            do {
                // Let quick replies and premoves supersede this request for free.
                try await Task.sleep(for: .milliseconds(350))
                let (line, audio) = try await cloud.render(script)
                try Task.checkCancellation()
                guard let self else { return }
                let player = try AVAudioPlayer(data: audio)
                guard player.play() else { throw URLError(.cannotDecodeContentData) }
                self.player = player
                self.caption = line
                self.status = "Cloud voice on"
            } catch {
                guard !Task.isCancelled else { return }
                self?.cloud = nil
                self?.status = "Voice unavailable · local captions only"
            }
        }
    }
}
#endif
