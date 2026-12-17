import Foundation

/// Alternates the first engine's color across consecutive games in a match.
public enum EngineMatchSchedule {
    public static func firstEngineColor(gameIndex: Int, startsWhite: Bool = true) -> PieceColor {
        let firstGame = gameIndex.isMultiple(of: 2)
        return firstGame == startsWhite ? .white : .black
    }
}
