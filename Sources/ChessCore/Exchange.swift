import Foundation

extension Position {
    /// The least valuable piece of `color` attacking `target` on `board`.
    static func leastValuableAttacker(on board: [Piece?], of target: Int, by color: PieceColor) -> Int? {
        attackers(on: board, of: target, by: color).min { a, b in
            (board[a]?.kind.exchangeValue ?? 0) < (board[b]?.kind.exchangeValue ?? 0)
        }
    }

    /// Static exchange evaluation: the material `color` expects to win (in centipawns) by
    /// starting a capture sequence on `target`, with both sides always recapturing with
    /// their least valuable unit and stopping when continuing would lose. Negative means
    /// the first capture loses material. Pins are ignored.
    public func exchangeGain(at target: Int, by color: PieceColor) -> Int {
        var board = self.board
        guard let victim = board[target], victim.color != color, victim.kind != .king else { return 0 }

        var gains: [Int] = []
        var onSquare = victim.kind.exchangeValue
        var side = color
        while let from = Position.leastValuableAttacker(on: board, of: target, by: side),
              let attacker = board[from] {
            if attacker.kind == .king {
                // The king may only capture onto a square the other side no longer attacks.
                var probe = board
                probe[from] = nil
                probe[target] = attacker
                if Position.leastValuableAttacker(on: probe, of: target, by: side.opposite) != nil { break }
            }
            // A pawn capturing onto the last rank promotes (to a queen): it gains the
            // promotion and leaves a queen on the square for any recapture.
            let promotes = attacker.kind == .pawn && (Sq.rank(target) == 0 || Sq.rank(target) == 7)
            let placed = promotes ? Piece(.queen, attacker.color) : attacker
            let promotionGain = promotes ? PieceKind.queen.value - PieceKind.pawn.value : 0
            gains.append(onSquare + promotionGain - (gains.last ?? 0))
            onSquare = placed.kind.exchangeValue
            board[from] = nil
            board[target] = placed
            side = side.opposite
        }
        guard !gains.isEmpty else { return 0 }
        var i = gains.count - 1
        while i > 0 {
            gains[i - 1] = -max(-gains[i - 1], gains[i])
            i -= 1
        }
        return gains[0]
    }

    /// Material the piece on `square` stands to lose if its opponent starts an exchange there.
    public func exposure(of square: Int) -> Int {
        guard let piece = board[square], piece.kind != .king else { return 0 }
        return max(0, exchangeGain(at: square, by: piece.color.opposite))
    }

    /// Every piece of `color` that can be won by exchange, worst first.
    public func threats(against color: PieceColor) -> [(square: Int, loss: Int)] {
        var list: [(square: Int, loss: Int)] = []
        for s in 0..<64 where board[s]?.color == color {
            let loss = exposure(of: s)
            if loss > 0 { list.append((s, loss)) }
        }
        return list.sorted { $0.loss > $1.loss }
    }
}
