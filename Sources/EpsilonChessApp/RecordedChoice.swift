import ChessCore

/// Snapshot only the boards adjacent to an accepted reply. A premove can
/// change the displayed position before SwiftUI renders that reply.
struct RecordedChoice {
    let decision: Decision
    let before: String?
    let after: String?

    init(decision: Decision, before: Position, after: Position) {
        self.decision = decision
        self.before = before.positionExplanation
        self.after = after.positionExplanation
    }

    var sourceLabel: String {
        if decision.source == .book || decision.source == .neural { return decision.source.label }
        // External UCI replies carry a placeholder .quiet with no Procedure trace.
        return decision.notes.isEmpty ? "Engine move" : decision.source.label
    }

    var explanation: String {
        if decision.source == .book {
            return "The opening book supplied \(decision.san) for this position. Epsilon skipped search and did not rank it by the static position estimate."
        }
        if decision.source == .neural {
            return "Epsilon Neural used its experimental evaluator during search. The classical board estimates shown here are for comparison only."
        }
        guard !decision.notes.isEmpty else {
            return "The engine returned \(decision.san) without a Procedure trace. The board estimates cannot tell us why it chose this move."
        }
        if let score = decision.evaluation {
            return "Epsilon evaluates positions along possible replies. The search reported \(score) for \(decision.san) from the mover’s perspective. Tactics and replies can outweigh an immediate positional gain. A comparison with the first choice is available only if verification finished and recorded both scores."
        }
        return "The Procedure checked threats and candidate moves in this position. See its recorded steps below. No deeper search score was recorded for \(decision.san)."
    }
}
