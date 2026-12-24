import Foundation

/// Engine-reported outcomes per thousand. No cross-engine calibration.
public struct ConsensusWDL: Equatable, Sendable {
    public let wins: Int
    public let draws: Int
    public let losses: Int

    public init?(_ wins: Int, _ draws: Int, _ losses: Int) {
        guard [wins, draws, losses].allSatisfy({ (0...1000).contains($0) }),
            wins + draws + losses == 1000
        else { return nil }
        self.wins = wins
        self.draws = draws
        self.losses = losses
    }
}

/// One independent engine's result, with scores relative to the side to move.
public struct EngineOpinion: Sendable {
    public let engineID: String
    public let move: Move
    public let evaluation: String?

    public let wdl: ConsensusWDL?

    public init(engineID: String, move: Move, evaluation: String?, wdl: ConsensusWDL? = nil) {
        self.wdl = wdl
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
    public let whiteWDL: [String: ConsensusWDL]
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
        var outcomes: [String: ConsensusWDL] = [:]
        for opinion in self.opinions {
            votes[opinion.move.uci, default: 0] += 1
            if let wdl = opinion.wdl {
                outcomes[opinion.engineID] =
                    position.sideToMove == .white
                    ? wdl : ConsensusWDL(wdl.losses, wdl.draws, wdl.wins)
            }
            if let raw = opinion.evaluation, let value = Double(raw), value.isFinite {
                scores[opinion.engineID] = position.sideToMove == .white ? value : -value
            }
        }
        moveVotes = votes
        whiteScores = scores
        whiteWDL = outcomes
        if scores.count >= 2, let low = scores.values.min(), let high = scores.values.max(),
            (high - low).isFinite
        {
            whiteScoreSpread = high - low
        } else {
            whiteScoreSpread = nil
        }
        agreement =
            self.opinions.count >= 2
            ? Double(votes.values.max() ?? 0) / Double(self.opinions.count) : nil
    }
}
