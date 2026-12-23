/// Counterfactual continuations never modify the original game.
public enum Counterfactual {
    public static func simulate(
        from game: GameRecord, atPly ply: Int, alternative: Move,
        maxPlies: Int, choose: (Position) -> Move?
    ) -> GameRecord? {
        guard (1...256).contains(maxPlies), var branch = game.fork(atPly: ply),
            branch.result == nil, branch.play(alternative)
        else { return nil }
        for _ in 1..<maxPlies {
            guard branch.result == nil, let move = choose(branch.current),
                branch.play(move)
            else { break }
        }
        return branch
    }
}
