import ChessCore
import Foundation
import Observation

@MainActor
@Observable
final class GameModel {
    private(set) var record = GameRecord()
    private(set) var humanColor: PieceColor = .white
    var flipped = false
    var selected: Int?
    /// Moves waiting for the player's choice of promotion piece.
    var promotionChoices: [Move]?
    /// The engine's explanation of its last move.
    private(set) var lastDecision: Decision?
    /// The procedure run for the player's side, on request.
    private(set) var hint: Decision?
    private(set) var isThinking = false

    private let engine = ProcedureEngine()
    private var thinkingID = 0
    /// Changes on every new game, so results computed for an earlier game are dropped.
    private var gameID = 0

    var position: Position { record.current }
    var result: GameResult? { record.result }
    var lastMove: Move? { record.moves.last }
    var isHumanTurn: Bool { result == nil && !isThinking && position.sideToMove == humanColor }
    var canUndo: Bool { !isThinking && !record.moves.isEmpty }

    /// White at the bottom unless the player has Black, inverted by `flipped`.
    var whiteAtBottom: Bool { (humanColor == .white) != flipped }

    var legalTargets: Set<Int> {
        guard let s = selected else { return [] }
        return Set(position.legalMoves().filter { $0.from == s }.map(\.to))
    }

    var status: String {
        if let result { return result.description }
        if isThinking { return "Thinking…" }
        let side = position.sideToMove == humanColor ? "Your move" : "Computer to move"
        return position.isInCheck ? "\(side): check." : "\(side)."
    }

    func tap(_ square: Int) {
        guard isHumanTurn else { return }
        if let from = selected {
            let options = position.legalMoves().filter { $0.from == from && $0.to == square }
            if options.count > 1 {
                promotionChoices = options
                return
            }
            if let move = options.first {
                play(move)
                return
            }
        }
        if let piece = position.board[square], piece.color == humanColor {
            selected = square == selected ? nil : square
        } else {
            selected = nil
        }
    }

    /// Starts a drag from `square` if it holds one of the player's pieces on their turn.
    /// The piece becomes the selection, so its legal targets show while dragging.
    func beginDrag(_ square: Int) -> Bool {
        guard isHumanTurn, let piece = position.board[square], piece.color == humanColor else { return false }
        selected = square
        return true
    }

    /// Ends a drag. A drop on a legal square plays the move (asking for the piece on a promotion);
    /// any other drop puts the piece back and keeps it selected, so a click can still finish the move.
    func drop(from: Int, to: Int?) {
        guard isHumanTurn, let to, to != from else { return }
        let options = position.legalMoves().filter { $0.from == from && $0.to == to }
        if options.count > 1 {
            selected = from
            promotionChoices = options
        } else if let move = options.first {
            play(move)
        }
    }

    func play(_ move: Move) {
        selected = nil
        promotionChoices = nil
        hint = nil
        guard record.play(move) else { return }
        engineMoveIfNeeded()
    }

    func newGame(as color: PieceColor) {
        thinkingID += 1
        gameID += 1
        isThinking = false
        record = GameRecord()
        humanColor = color
        flipped = false
        selected = nil
        promotionChoices = nil
        lastDecision = nil
        hint = nil
        engineMoveIfNeeded()
    }

    func undo() {
        guard canUndo else { return }
        record.undo()
        if position.sideToMove != humanColor { record.undo() }
        selected = nil
        hint = nil
        lastDecision = nil
        engineMoveIfNeeded()
    }

    func requestHint() {
        guard isHumanTurn else { return }
        let start = position
        let game = gameID
        let engine = engine
        Task {
            let decision = await Task.detached(priority: .userInitiated) { engine.decide(start) }.value
            guard self.gameID == game, self.position == start, self.isHumanTurn else { return }
            self.hint = decision
        }
    }

    private func engineMoveIfNeeded() {
        guard result == nil, position.sideToMove != humanColor else { return }
        thinkingID += 1
        let id = thinkingID
        let start = position
        let engine = engine
        isThinking = true
        Task {
            let decision = await Task.detached(priority: .userInitiated) { engine.decide(start) }.value
            // A short pause so the move does not appear instantly.
            try? await Task.sleep(for: .milliseconds(300))
            guard id == self.thinkingID, self.position == start else { return }
            self.isThinking = false
            guard let decision else { return }
            self.lastDecision = decision
            self.hint = nil
            self.record.play(decision.move)
        }
    }
}
