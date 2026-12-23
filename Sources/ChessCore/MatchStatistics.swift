import Foundation

/// Descriptive score for completed games; no independent-game confidence claim.
public struct MatchStatistics: Sendable {
    public let wins: Int
    public let draws: Int
    public let losses: Int
    public init?(wins: Int, draws: Int, losses: Int) {
        guard wins >= 0, draws >= 0, losses >= 0,
            wins <= 1_000_000_000, draws <= 1_000_000_000, losses <= 1_000_000_000
        else { return nil }
        self.wins = wins; self.draws = draws; self.losses = losses
    }
    public var games: Double { Double(wins) + Double(draws) + Double(losses) }
    public var score: Double? {
        games > 0 ? (Double(wins) + 0.5 * Double(draws)) / games : nil
    }
    /// Logistic rating difference, not absolute Elo. Perfect scores have no finite estimate.
    public var eloDifference: Double? {
        guard let s = score, s > 0, s < 1 else { return nil }
        return 400 * log10(s / (1 - s))
    }
}
