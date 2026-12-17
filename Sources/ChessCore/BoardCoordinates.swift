import Foundation

/// A zero-based display-grid coordinate for a chess square.
public struct BoardGridCoordinate: Equatable, Sendable {
    public let row: Int
    public let column: Int

    public init(row: Int, column: Int) {
        self.row = row
        self.column = column
    }
}

/// Converts between engine square indices and the visible board grid.
///
/// The engine uses a1 = 0 and h8 = 63. Display row zero is the top edge
/// of the board, so the mapping depends on which color is at the bottom.
public enum BoardCoordinates {
    public static func square(row: Int, column: Int, whiteAtBottom: Bool) -> Int? {
        guard (0..<8).contains(row), (0..<8).contains(column) else { return nil }
        let rank = whiteAtBottom ? 7 - row : row
        let file = whiteAtBottom ? column : 7 - column
        return rank * 8 + file
    }

    public static func displayPosition(for square: Int, whiteAtBottom: Bool) -> BoardGridCoordinate? {
        guard (0..<64).contains(square) else { return nil }
        let rank = square / 8
        let file = square % 8
        return BoardGridCoordinate(
            row: whiteAtBottom ? 7 - rank : rank,
            column: whiteAtBottom ? file : 7 - file
        )
    }
}
