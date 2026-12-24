import EpsilonEngineFFI

/// A draft can have missing kings. Never ask for legal moves until it passes
/// the native setup checks.
public struct PositionDraft: Equatable, Sendable {
    public static let halfmoveRange = 0...Int(UInt16.max)
    public static let fullmoveRange = 1...Int(UInt16.max)

    public private(set) var board: [Piece?]
    public var turn: PieceColor
    public var rights: Set<Character>
    public var target: String
    public var halfmove: Int
    public var fullmove: Int

    public init(_ position: Position) {
        board = position.board
        turn = position.sideToMove
        let fields = position.fen.split(separator: " ")
        rights = Set(fields[2].filter { $0 != "-" })
        target = String(fields[3])
        halfmove = position.halfmoveClock
        fullmove = position.fullmoveNumber
    }

    public mutating func place(_ piece: Piece?, at square: Int) {
        guard board.indices.contains(square) else { return }
        board[square] = piece
    }

    public mutating func clear() {
        board = Array(repeating: nil, count: 64)
        turn = .white
        rights = []
        target = "-"
        halfmove = 0
        fullmove = 1
    }

    public var fen: String {
        var ranks: [String] = []
        for rank in (0..<8).reversed() {
            var row = ""
            var empty = 0
            for file in 0..<8 {
                guard let piece = board[rank * 8 + file] else {
                    empty += 1
                    continue
                }
                if empty > 0 { row += String(empty); empty = 0 }
                row.append(piece.fenLetter)
            }
            if empty > 0 { row += String(empty) }
            ranks.append(row)
        }
        let side = turn == .white ? "w" : "b"
        let flags = "KQkq".filter { rights.contains($0) }
        return
            "\(ranks.joined(separator: "/")) \(side) \(flags.isEmpty ? "-" : flags) \(target) \(halfmove) \(fullmove)"
    }

    public struct Invalid: Error {
        public let message: String
    }

    public func validate() -> Result<Position, Invalid> {
        guard Self.halfmoveRange.contains(halfmove), Self.fullmoveRange.contains(fullmove) else {
            return .failure(Invalid(message: "Use a halfmove clock of 0–65535 and a move number of 1–65535."))
        }
        guard target == "-" || (target.utf8.count == 2 && Sq.parse(target) != nil),
            rights.isSubset(of: Set("KQkq"))
        else {
            return .failure(Invalid(message: "Check castling rights and the en passant square."))
        }
        let source = fen
        if let reason = ec_setup_error(source) {
            defer { ec_string_free(reason) }
            return .failure(Invalid(message: String(cString: reason)))
        }
        guard let position = Position(fen: source), position.fen == source else {
            return .failure(Invalid(message: "The engine could not load this position."))
        }
        return .success(position)
    }
}
