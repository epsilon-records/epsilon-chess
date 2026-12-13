import Foundation

public enum GameResult: Equatable, Sendable {
    case checkmate(winner: PieceColor)
    case stalemate
    case fiftyMoveRule
    case threefoldRepetition
    case insufficientMaterial
    case resignation(winner: PieceColor)
    case drawAgreed
    case timeForfeit(winner: PieceColor)
    /// A flag fell, but the other side cannot checkmate.
    case timeoutWithInsufficientMaterial

    public var description: String {
        switch self {
        case .checkmate(let winner): return "Checkmate. \(winner.name) wins."
        case .stalemate: return "Draw by stalemate."
        case .fiftyMoveRule: return "Draw by the fifty-move rule."
        case .threefoldRepetition: return "Draw by threefold repetition."
        case .insufficientMaterial: return "Draw by insufficient material."
        case .resignation(let winner): return "\(winner.opposite.name) resigns. \(winner.name) wins."
        case .drawAgreed: return "Draw by agreement."
        case .timeForfeit(let winner): return "\(winner.opposite.name) lost on time. \(winner.name) wins."
        case .timeoutWithInsufficientMaterial: return "Draw: time ran out, but the opponent cannot checkmate."
        }
    }
}

/// A game from its starting position, with every position and move kept for undo and repetition.
public struct GameRecord: Sendable {
    public private(set) var positions: [Position]
    public private(set) var moves: [Move] = []
    public private(set) var sanMoves: [String] = []
    /// A result decided off the board: a resignation or an agreed draw.
    public private(set) var adjudication: GameResult?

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

    /// `color` resigns; the other side wins. Ignored once the game is over.
    public mutating func resign(_ color: PieceColor) {
        guard result == nil else { return }
        adjudication = .resignation(winner: color.opposite)
    }

    /// Both sides agree to a draw. Ignored once the game is over.
    public mutating func agreeDraw() {
        guard result == nil else { return }
        adjudication = .drawAgreed
    }

    /// `color` ran out of time. It loses unless the opponent has no way to checkmate.
    public mutating func flagFell(_ color: PieceColor) {
        guard result == nil else { return }
        adjudication = current.hasMatingMaterial(color.opposite)
            ? .timeForfeit(winner: color.opposite)
            : .timeoutWithInsufficientMaterial
    }

    /// Takes back the last move, or first a resignation or agreed draw.
    public mutating func undo() {
        if adjudication != nil {
            adjudication = nil
            return
        }
        guard !moves.isEmpty else { return }
        moves.removeLast()
        sanMoves.removeLast()
        positions.removeLast()
    }

    public var result: GameResult? {
        if let adjudication { return adjudication }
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
