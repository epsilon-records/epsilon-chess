/// A legal candidate, not a claim of novelty or objective advantage.
public struct OpeningCandidate: Sendable {
    public let moves: [String]
    public let san: [String]
    public let resultingFEN: String

    public init?(start: Position = .start, moves: [String]) {
        guard !moves.isEmpty, moves.count <= 128 else { return nil }
        var game = GameRecord(start: start)
        for token in moves {
            guard let move = game.current.legalMoves().first(where: { $0.uci == token }),
                game.play(move)
            else { return nil }
        }
        self.moves = game.moves.map(\.uci)
        san = game.sanMoves
        resultingFEN = game.current.fen
    }
}
