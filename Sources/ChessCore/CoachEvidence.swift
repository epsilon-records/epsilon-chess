/// Only a fully validated continuation becomes coach evidence.
public struct CoachEvidence: Sendable {
    public let initialFEN: String
    public let uci: [String]
    public let san: [String]
    public let finalFEN: String

    public init?(position: Position, continuation: [String]) {
        guard !continuation.isEmpty, continuation.count <= 256 else { return nil }
        var game = GameRecord(start: position)
        for token in continuation {
            guard let move = game.current.legalMoves().first(where: { $0.uci == token }),
                game.play(move)
            else { return nil }
        }
        initialFEN = position.fen
        uci = game.moves.map(\.uci)
        san = game.sanMoves
        finalFEN = game.current.fen
    }
}
