/// Resolve a queued coordinate move only against the resulting authoritative position.
public enum PremoveResolver {
    public static func resolve(_ queued: Move, in position: Position, for player: PieceColor) -> Move? {
        guard position.sideToMove == player,
            (0..<64).contains(queued.from), (0..<64).contains(queued.to),
            position.board[queued.from]?.color == player
        else { return nil }
        let matches = position.legalMoves().filter { $0.from == queued.from && $0.to == queued.to }
        if let promotion = queued.promotion {
            return matches.first { $0.promotion == promotion }
        }
        return matches.first { $0.promotion == .queen } ?? matches.first
    }
}
