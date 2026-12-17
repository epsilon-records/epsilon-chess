import Foundation

/// Alternates the first engine's color across consecutive games in a match.
public enum EngineMatchSchedule {
    public static func firstEngineColor(gameIndex: Int) -> PieceColor {
        gameIndex.isMultiple(of: 2) ? .white : .black
    }
}
