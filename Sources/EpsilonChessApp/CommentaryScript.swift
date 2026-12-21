#if os(macOS)
import ChessCore

/// Only describe committed moves for offline speech.
struct CommentaryScript {
    let choices: [String]
    let clipID: String
    let priority: Int

    init?(before: Position, move: Move, speaker: MoveSpeaker, quality: MoveQuality?, variant: Int = 0) {
        guard before.legalMoves().contains(move), let piece = before.board[move.from] else { return nil }
        let san = before.san(move)
        var tactic: String?
        if case .epsilon(let decision) = speaker {
            guard decision.move == move, decision.san == san else { return nil }
            switch decision.source {
            case .fork: tactic = "A fork! Two targets at once."
            case .pin: tactic = "A pin! That piece is tied down."
            case .skewer: tactic = "A skewer! Two targets in a line."
            default: break
            }
        }

        let side = piece.color.name
        let square = Sq.name(move.to)
        let action = move.isCastle ? "\(side) castles" : "\(side)’s \(piece.kind.name) to \(square)"
        let lines: [String]
        if san.hasSuffix("#") {
            clipID = "mate"
            priority = 5
            lines = ["Checkmate! \(side) wins it on \(square)!", "\(action)… and that’s mate!",
                     "Game over! \(side) delivers checkmate!"]
        } else if quality?.moment == "sacrifice" || quality?.label == "Brilliant" {
            clipID = "sacrifice-\(piece.kind.name)"
            priority = 4
            let name = piece.kind.name
            lines = ["Wait… \(side) sacrifices the \(name)!", "A \(name) sacrifice on \(square)! Incredible!",
                     "Brilliant! \(side) gives up the \(name)!"]
        } else if quality?.moment == "offer" {
            clipID = "offer"
            priority = 4
            let name = piece.kind.name
            lines = ["What a risk! \(side) offers the \(name)!", "A \(name) offer on \(square)!",
                     "\(action)… that’s a sacrifice offer!"]
        } else if quality?.moment == "missedMate" {
            clipID = "missed-mate"
            priority = 4
            lines = ["Oh! \(side) missed a forced mate!", "\(action)… the win slips away!",
                     "What an escape! \(side) had a mate!"]
        } else if quality?.label == "Great" {
            clipID = "save"
            priority = 4
            lines = ["What a save! \(action)!", "\(side) escapes a mating net! Incredible!",
                     "\(action)! The only way out of mate!"]
        } else if case .epsilon(let decision) = speaker, decision.source == .tempo,
                  quality?.label != "Mistake" {
            clipID = "tactic"
            priority = 2
            lines = ["\(action)! \(side) gains tempo with the attack.",
                     "A forcing attack: \(action)!",
                     "\(action)… that’s tempo through the threat."]
        } else if quality?.label == "Blunder" || (quality?.loss ?? 0) >= 200 {
            clipID = "blunder"
            priority = 3
            lines = ["Oh no! \(action)… a blunder!", "A huge swing! \(side) slips on \(square)!",
                     "\(action)? Ouch! A costly blunder."]
        } else if quality?.moment == "swing" {
            clipID = "swing"
            priority = 2
            lines = ["\(action)… the balance shifts!", "That changes things! A mistake by \(side).",
                     "Oh! \(side) gives up ground on \(square)."]
        } else if let promotion = move.promotion {
            clipID = "promotion"
            priority = 2
            lines = ["\(side) promotes to a \(promotion.name)!", "A new \(promotion.name) on \(square)!",
                     "All the way! \(side) has a new \(promotion.name)!"]
        } else if move.isEnPassant {
            clipID = "en-passant"
            priority = 1
            lines = ["En passant! \(side) takes the pawn in passing.", "That’s en passant! \(action).",
                     "\(side) captures on \(square)… en passant!"]
        } else if let tactic, quality?.label != "Mistake" {
            clipID = "tactic"
            priority = 1
            lines = ["\(action)! \(tactic)", "\(tactic) Look at \(side)’s \(piece.kind.name) on \(square)!",
                     "Clever! \(action). \(tactic)"]
        } else {
            return nil
        }
        let offset = variant % lines.count
        choices = Array(lines[offset...] + lines[..<offset])
    }
}
#endif
