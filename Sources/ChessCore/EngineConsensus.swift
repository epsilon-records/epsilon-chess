import Foundation

/// One independent engine's result, with scores relative to the side to move.
public struct EngineOpinion: Sendable {
    public let engineID: String
    public let move: Move
    public let evaluation: String?

    public init(engineID: String, move: Move, evaluation: String?) {
        self.engineID = engineID
        self.move = move
        self.evaluation = evaluation
    }
}

public struct EngineConsensus: Sendable {
    public let opinions: [EngineOpinion]
    public let moveVotes: [String: Int]
    /// Nil for fewer than two comparable numeric evaluations. Mate scores are not pawn scores.
    public let whiteScoreSpread: Double?
    public let whiteScores: [String: Double]
    /// Fraction supporting the most popular move, not a probability that it is best.
    public let agreement: Double?

    public init(position: Position, opinions: [EngineOpinion]) {
        let legal = Set(position.legalMoves().map(\.uci))
        let counts = Dictionary(grouping: opinions, by: \.engineID)
        self.opinions = opinions.filter {
            !$0.engineID.isEmpty && counts[$0.engineID]?.count == 1 && legal.contains($0.move.uci)
        }
        var votes: [String: Int] = [:]
        var scores: [String: Double] = [:]
        for opinion in self.opinions {
            votes[opinion.move.uci, default: 0] += 1
            if let raw = opinion.evaluation, let value = Double(raw), value.isFinite {
                scores[opinion.engineID] = position.sideToMove == .white ? value : -value
            }
        }
        moveVotes = votes
        whiteScores = scores
        if scores.count >= 2, let low = scores.values.min(), let high = scores.values.max(),
           (high - low).isFinite {
            whiteScoreSpread = high - low
        } else {
            whiteScoreSpread = nil
        }
        agreement = self.opinions.count >= 2
            ? Double(votes.values.max() ?? 0) / Double(self.opinions.count) : nil
    }
}
