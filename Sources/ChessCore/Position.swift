import Foundation

public struct CastlingRights: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let whiteKingside = CastlingRights(rawValue: 1)
    public static let whiteQueenside = CastlingRights(rawValue: 2)
    public static let blackKingside = CastlingRights(rawValue: 4)
    public static let blackQueenside = CastlingRights(rawValue: 8)
    public static let all: CastlingRights = [.whiteKingside, .whiteQueenside, .blackKingside, .blackQueenside]
}

/// A complete chess position: placement, side to move, castling rights,
/// en passant square and move counters.
public struct Position: Hashable, Sendable {
    public internal(set) var board: [Piece?]
    public internal(set) var sideToMove: PieceColor
    public internal(set) var castling: CastlingRights
    public internal(set) var enPassant: Int?
    public internal(set) var halfmoveClock: Int
    public internal(set) var fullmoveNumber: Int

    public static let startFEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    public static var start: Position { Position(fen: startFEN)! }

    static let knightDeltas: [(Int, Int)] = [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
    static let kingDeltas: [(Int, Int)] = [(1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0), (-1, -1), (0, -1), (1, -1)]
    static let rookDirections: [(Int, Int)] = [(1, 0), (-1, 0), (0, 1), (0, -1)]
    static let bishopDirections: [(Int, Int)] = [(1, 1), (1, -1), (-1, 1), (-1, -1)]

    // MARK: FEN

    public init?(fen: String) {
        let parts = fen.split(separator: " ").map(String.init)
        guard parts.count >= 4 else { return nil }

        var board = [Piece?](repeating: nil, count: 64)
        let rows = parts[0].split(separator: "/", omittingEmptySubsequences: false)
        guard rows.count == 8 else { return nil }
        for (index, row) in rows.enumerated() {
            let rank = 7 - index
            var file = 0
            for ch in row {
                if let skip = ch.wholeNumberValue {
                    file += skip
                    continue
                }
                guard file < 8, let piece = Piece(fenLetter: ch) else { return nil }
                board[rank * 8 + file] = piece
                file += 1
            }
            guard file == 8 else { return nil }
        }

        switch parts[1] {
        case "w": sideToMove = .white
        case "b": sideToMove = .black
        default: return nil
        }

        var rights: CastlingRights = []
        for ch in parts[2] {
            switch ch {
            case "K": rights.insert(.whiteKingside)
            case "Q": rights.insert(.whiteQueenside)
            case "k": rights.insert(.blackKingside)
            case "q": rights.insert(.blackQueenside)
            case "-": break
            default: return nil
            }
        }

        self.board = board
        castling = rights
        enPassant = parts[3] == "-" ? nil : Sq.parse(parts[3])
        halfmoveClock = parts.count > 4 ? Int(parts[4]) ?? 0 : 0
        fullmoveNumber = parts.count > 5 ? Int(parts[5]) ?? 1 : 1
    }

    public var fen: String {
        var rows: [String] = []
        for rank in stride(from: 7, through: 0, by: -1) {
            var row = ""
            var empty = 0
            for file in 0..<8 {
                if let piece = board[rank * 8 + file] {
                    if empty > 0 { row += String(empty); empty = 0 }
                    row.append(piece.fenLetter)
                } else {
                    empty += 1
                }
            }
            if empty > 0 { row += String(empty) }
            rows.append(row)
        }
        var rights = ""
        if castling.contains(.whiteKingside) { rights += "K" }
        if castling.contains(.whiteQueenside) { rights += "Q" }
        if castling.contains(.blackKingside) { rights += "k" }
        if castling.contains(.blackQueenside) { rights += "q" }
        if rights.isEmpty { rights = "-" }
        let ep = enPassant.map(Sq.name) ?? "-"
        let side = sideToMove == .white ? "w" : "b"
        return "\(rows.joined(separator: "/")) \(side) \(rights) \(ep) \(halfmoveClock) \(fullmoveNumber)"
    }

    /// Identifies a position for the repetition rule: placement, side, castling and en passant.
    /// The en passant square counts only when a legal en passant capture exists.
    public var repetitionKey: String {
        var parts = fen.split(separator: " ").prefix(4).map(String.init)
        if enPassant != nil, !legalMoves().contains(where: { $0.isEnPassant }) {
            parts[3] = "-"
        }
        return parts.joined(separator: " ")
    }

    static func increment(_ counter: Int) -> Int {
        counter == Int.max ? counter : counter + 1
    }

    // MARK: Attacks

    /// The first occupied square from `s` (exclusive) in direction (df, dr), if any.
    static func firstPiece(on board: [Piece?], from s: Int, _ df: Int, _ dr: Int) -> Int? {
        var f = Sq.file(s) + df
        var r = Sq.rank(s) + dr
        while let t = Sq.make(f, r) {
            if board[t] != nil { return t }
            f += df
            r += dr
        }
        return nil
    }

    /// Squares holding pieces of `color` that attack `target` on `board`.
    static func attackers(on board: [Piece?], of target: Int, by color: PieceColor) -> [Int] {
        var result: [Int] = []
        let f = Sq.file(target)
        let r = Sq.rank(target)

        // A pawn attacks diagonally forward, so its attackers stand one rank behind the target.
        for df in [-1, 1] {
            if let s = Sq.make(f + df, r - color.forward), let p = board[s], p.color == color, p.kind == .pawn {
                result.append(s)
            }
        }
        for (df, dr) in knightDeltas {
            if let s = Sq.make(f + df, r + dr), let p = board[s], p.color == color, p.kind == .knight {
                result.append(s)
            }
        }
        for (df, dr) in kingDeltas {
            if let s = Sq.make(f + df, r + dr), let p = board[s], p.color == color, p.kind == .king {
                result.append(s)
            }
        }
        for (df, dr) in rookDirections {
            if let s = firstPiece(on: board, from: target, df, dr), let p = board[s], p.color == color,
               p.kind == .rook || p.kind == .queen {
                result.append(s)
            }
        }
        for (df, dr) in bishopDirections {
            if let s = firstPiece(on: board, from: target, df, dr), let p = board[s], p.color == color,
               p.kind == .bishop || p.kind == .queen {
                result.append(s)
            }
        }
        return result
    }

    public func attackers(of target: Int, by color: PieceColor) -> [Int] {
        Position.attackers(on: board, of: target, by: color)
    }

    public func isAttacked(_ square: Int, by color: PieceColor) -> Bool {
        !attackers(of: square, by: color).isEmpty
    }

    /// Squares the piece on `s` attacks (for pawns, the two capture squares).
    public func attackedSquares(from s: Int) -> [Int] {
        guard let piece = board[s] else { return [] }
        let f = Sq.file(s)
        let r = Sq.rank(s)
        var out: [Int] = []
        switch piece.kind {
        case .pawn:
            for df in [-1, 1] {
                if let t = Sq.make(f + df, r + piece.color.forward) { out.append(t) }
            }
        case .knight, .king:
            let deltas = piece.kind == .knight ? Position.knightDeltas : Position.kingDeltas
            for (df, dr) in deltas {
                if let t = Sq.make(f + df, r + dr) { out.append(t) }
            }
        case .bishop, .rook, .queen:
            for (df, dr) in piece.kind.slidingDirections ?? [] {
                var ff = f + df
                var rr = r + dr
                while let t = Sq.make(ff, rr) {
                    out.append(t)
                    if board[t] != nil { break }
                    ff += df
                    rr += dr
                }
            }
        }
        return out
    }

    public func kingSquare(of color: PieceColor) -> Int? {
        board.firstIndex(of: Piece(.king, color))
    }

    public func inCheck(_ color: PieceColor) -> Bool {
        guard let k = kingSquare(of: color) else { return false }
        return isAttacked(k, by: color.opposite)
    }

    public var isInCheck: Bool { inCheck(sideToMove) }

    // MARK: Move generation

    func pseudoLegalMoves() -> [Move] {
        var moves: [Move] = []
        moves.reserveCapacity(64)
        let us = sideToMove
        for s in 0..<64 {
            guard let piece = board[s], piece.color == us else { continue }
            let f = Sq.file(s)
            let r = Sq.rank(s)
            switch piece.kind {
            case .pawn:
                let dir = us.forward
                let startRank = us == .white ? 1 : 6
                if let one = Sq.make(f, r + dir), board[one] == nil {
                    addPawnMove(&moves, from: s, to: one)
                    if r == startRank, let two = Sq.make(f, r + 2 * dir), board[two] == nil {
                        moves.append(Move(from: s, to: two))
                    }
                }
                for df in [-1, 1] {
                    guard let t = Sq.make(f + df, r + dir) else { continue }
                    if let target = board[t] {
                        if target.color != us { addPawnMove(&moves, from: s, to: t) }
                    } else if t == enPassant, Sq.rank(t) == (us == .white ? 5 : 2),
                              board[t - 8 * dir] == Piece(.pawn, us.opposite) {
                        // Only a real en passant target: the right rank, with the enemy pawn behind it.
                        moves.append(Move(from: s, to: t, isEnPassant: true))
                    }
                }
            case .knight, .king:
                let deltas = piece.kind == .knight ? Position.knightDeltas : Position.kingDeltas
                for (df, dr) in deltas {
                    if let t = Sq.make(f + df, r + dr), board[t]?.color != us {
                        moves.append(Move(from: s, to: t))
                    }
                }
                if piece.kind == .king { addCastling(&moves, king: s) }
            case .bishop, .rook, .queen:
                for t in attackedSquares(from: s) where board[t]?.color != us {
                    moves.append(Move(from: s, to: t))
                }
            }
        }
        return moves
    }

    private func addPawnMove(_ moves: inout [Move], from: Int, to: Int) {
        let rank = Sq.rank(to)
        if rank == 0 || rank == 7 {
            for kind in [PieceKind.queen, .rook, .bishop, .knight] {
                moves.append(Move(from: from, to: to, promotion: kind))
            }
        } else {
            moves.append(Move(from: from, to: to))
        }
    }

    private func addCastling(_ moves: inout [Move], king s: Int) {
        let us = sideToMove
        let them = us.opposite
        let home = us == .white ? 0 : 56
        guard s == home + 4, !inCheck(us) else { return }
        let rook = Piece(.rook, us)
        let kingside: CastlingRights = us == .white ? .whiteKingside : .blackKingside
        let queenside: CastlingRights = us == .white ? .whiteQueenside : .blackQueenside

        if castling.contains(kingside), board[home + 7] == rook,
           board[home + 5] == nil, board[home + 6] == nil,
           !isAttacked(home + 5, by: them), !isAttacked(home + 6, by: them) {
            moves.append(Move(from: s, to: home + 6, isCastle: true))
        }
        if castling.contains(queenside), board[home] == rook,
           board[home + 1] == nil, board[home + 2] == nil, board[home + 3] == nil,
           !isAttacked(home + 3, by: them), !isAttacked(home + 2, by: them) {
            moves.append(Move(from: s, to: home + 2, isCastle: true))
        }
    }

    public func legalMoves() -> [Move] {
        let us = sideToMove
        return pseudoLegalMoves().filter { !applying($0).inCheck(us) }
    }

    public var hasLegalMove: Bool {
        let us = sideToMove
        return pseudoLegalMoves().contains { !applying($0).inCheck(us) }
    }

    public var isCheckmate: Bool { isInCheck && !hasLegalMove }
    public var isStalemate: Bool { !isInCheck && !hasLegalMove }

    /// The piece a move captures, if any (including en passant).
    public func capturedPiece(_ m: Move) -> Piece? {
        if m.isEnPassant { return Piece(.pawn, sideToMove.opposite) }
        return board[m.to]
    }

    // MARK: Making moves

    private static func rightsLost(touching s: Int) -> CastlingRights {
        switch s {
        case 4: return [.whiteKingside, .whiteQueenside]
        case 0: return .whiteQueenside
        case 7: return .whiteKingside
        case 60: return [.blackKingside, .blackQueenside]
        case 56: return .blackQueenside
        case 63: return .blackKingside
        default: return []
        }
    }

    /// The position after `m`. The move is assumed to be pseudo-legal.
    public func applying(_ m: Move) -> Position {
        var next = self
        guard let piece = board[m.from] else { return next }
        let us = piece.color
        let captured = capturedPiece(m)

        next.board[m.from] = nil
        if m.isEnPassant { next.board[m.to - 8 * us.forward] = nil }
        next.board[m.to] = m.promotion.map { Piece($0, us) } ?? piece

        if m.isCastle {
            let home = us == .white ? 0 : 56
            if m.to == home + 6 {
                next.board[home + 5] = next.board[home + 7]
                next.board[home + 7] = nil
            } else if m.to == home + 2 {
                next.board[home + 3] = next.board[home]
                next.board[home] = nil
            }
        }

        next.castling.subtract(Position.rightsLost(touching: m.from))
        next.castling.subtract(Position.rightsLost(touching: m.to))
        next.enPassant = (piece.kind == .pawn && abs(m.to - m.from) == 16) ? (m.from + m.to) / 2 : nil
        // Counters saturate rather than overflow, so a FEN with huge counters cannot trap.
        next.halfmoveClock = (piece.kind == .pawn || captured != nil) ? 0 : Position.increment(halfmoveClock)
        if us == .black { next.fullmoveNumber = Position.increment(fullmoveNumber) }
        next.sideToMove = us.opposite
        return next
    }

    // MARK: Notation

    /// Standard algebraic notation for a legal move, for example "Nbd7", "exd5", "O-O" or "Qh7#".
    public func san(_ m: Move) -> String {
        guard let piece = board[m.from] else { return m.uci }
        var text: String
        if m.isCastle {
            text = Sq.file(m.to) == 6 ? "O-O" : "O-O-O"
        } else {
            let isCapture = capturedPiece(m) != nil
            if piece.kind == .pawn {
                text = isCapture ? Sq.fileLetter(m.from) + "x" : ""
                text += Sq.name(m.to)
                if let promo = m.promotion { text += "=" + promo.sanLetter }
            } else {
                text = piece.kind.sanLetter
                let rivals = legalMoves().filter {
                    $0.to == m.to && $0.from != m.from && board[$0.from]?.kind == piece.kind
                }
                if !rivals.isEmpty {
                    let shareFile = rivals.contains { Sq.file($0.from) == Sq.file(m.from) }
                    let shareRank = rivals.contains { Sq.rank($0.from) == Sq.rank(m.from) }
                    if !shareFile {
                        text += Sq.fileLetter(m.from)
                    } else if !shareRank {
                        text += String(Sq.rank(m.from) + 1)
                    } else {
                        text += Sq.name(m.from)
                    }
                }
                if isCapture { text += "x" }
                text += Sq.name(m.to)
            }
        }
        let after = applying(m)
        if after.isInCheck { text += after.hasLegalMove ? "+" : "#" }
        return text
    }

    /// True when neither side can possibly deliver mate: K v K, K+minor v K, or only
    /// bishops left, all on squares of one colour. Opposite-coloured bishops are not a dead draw.
    public var hasInsufficientMaterial: Bool {
        let others = (0..<64).compactMap { s -> (square: Int, piece: Piece)? in
            guard let p = board[s], p.kind != .king else { return nil }
            return (s, p)
        }
        if others.isEmpty { return true }
        if others.count == 1, others[0].piece.kind == .knight || others[0].piece.kind == .bishop { return true }
        if others.allSatisfy({ $0.piece.kind == .bishop }) {
            let colours = Set(others.map { (Sq.file($0.square) + Sq.rank($0.square)) % 2 })
            return colours.count == 1
        }
        return false
    }
}
