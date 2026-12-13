import Foundation

public enum GameResult: Equatable, Sendable {
    case checkmate(winner: PieceColor)
    case stalemate
    case fiftyMoveRule
    case threefoldRepetition
    case insufficientMaterial

    public var description: String {
        switch self {
        case .checkmate(let winner): return "Checkmate. \(winner.name) wins."
        case .stalemate: return "Draw by stalemate."
        case .fiftyMoveRule: return "Draw by the fifty-move rule."
        case .threefoldRepetition: return "Draw by threefold repetition."
        case .insufficientMaterial: return "Draw by insufficient material."
        }
    }
}

/// A game from its starting position, with every position and move kept for undo and repetition.
public struct GameRecord: Sendable {
    public private(set) var positions: [Position]
    public private(set) var moves: [Move] = []
    public private(set) var sanMoves: [String] = []

    public init(start: Position = .start) {
        positions = [start]
    }

    public var current: Position { positions[positions.count - 1] }

    /// Plays `m` if it is legal in the current position. Returns whether it was played.
    @discardableResult
    public mutating func play(_ m: Move) -> Bool {
        let position = current
        guard result == nil, position.legalMoves().contains(m) else { return false }
        sanMoves.append(position.san(m))
        moves.append(m)
        positions.append(position.applying(m))
        return true
    }

    public mutating func undo() {
        guard !moves.isEmpty else { return }
        moves.removeLast()
        sanMoves.removeLast()
        positions.removeLast()
    }

    public var result: GameResult? {
        let position = current
        if !position.hasLegalMove {
            return position.isInCheck ? .checkmate(winner: position.sideToMove.opposite) : .stalemate
        }
        if position.halfmoveClock >= 100 { return .fiftyMoveRule }
        if position.hasInsufficientMaterial { return .insufficientMaterial }
        let key = position.repetitionKey
        if positions.filter({ $0.repetitionKey == key }).count >= 3 { return .threefoldRepetition }
        return nil
    }
}
