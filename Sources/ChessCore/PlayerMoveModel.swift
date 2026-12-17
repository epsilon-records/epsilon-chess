/// An empirical position-conditioned policy, not a trained neural model.
public struct PlayerMoveModel: Sendable {
    private var counts: [String: [String: Int]] = [:]
    public init() {}

    public mutating func observe(position: Position, move: Move) {
        guard position.legalMoves().contains(where: { $0.uci == move.uci }) else { return }
        let key = Self.key(position)
        let previous = counts[key]?[move.uci] ?? 0
        if previous < Int.max { counts[key, default: [:]][move.uci] = previous + 1 }
    }

    public func distribution(in position: Position) -> [String: Double] {
        let legal = Set(position.legalMoves().map(\.uci))
        let observed = (counts[Self.key(position)] ?? [:]).filter { legal.contains($0.key) }
        let total = observed.values.reduce(0.0) { $0 + Double($1) }
        guard total > 0 else { return [:] }
        return observed.mapValues { Double($0) / total }
    }

    private static func key(_ p: Position) -> String {
        p.fen.split(separator: " ").prefix(4).joined(separator: " ")
    }
}
