import Foundation

/// A privacy-preserving opening book learned only from moves played in this installation.
public struct LearnedOpeningBook: Codable, Sendable {
    private var moveCounts: [String: [String: Int]]

    public init() {
        moveCounts = [:]
    }

    /// Record a legal move from the first 20 full moves of a local game.
    public mutating func record(position: Position, move: Move) {
        guard position.fullmoveNumber <= 20,
            position.legalMoves().contains(where: { $0.uci == move.uci })
        else { return }
        let positionKey = key(for: position)
        var counts = moveCounts[positionKey] ?? [:]
        counts[move.uci, default: 0] += 1
        moveCounts[positionKey] = counts
    }

    /// Return the most frequently played legal move for this exact position.
    public func bestMove(in position: Position) -> Move? {
        guard position.fullmoveNumber <= 20,
            let counts = moveCounts[key(for: position)]
        else { return nil }
        return position.legalMoves()
            .filter { counts[$0.uci] != nil }
            .max { lhs, rhs in
                let leftCount = counts[lhs.uci, default: 0]
                let rightCount = counts[rhs.uci, default: 0]
                return leftCount == rightCount ? lhs.uci > rhs.uci : leftCount < rightCount
            }
    }

    private func key(for position: Position) -> String {
        position.fen.split(separator: " ").prefix(4).joined(separator: " ")
    }

    public var learnedPositionCount: Int { moveCounts.count }
    public var learnedMoveCount: Int { moveCounts.values.reduce(0) { $0 + $1.values.reduce(0, +) } }

    public mutating func reset() {
        moveCounts.removeAll()
    }
}
