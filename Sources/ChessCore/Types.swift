import Foundation

// Value types for the board as the app shows it. The rules and the engine live in Rust
// (engine/); see Engine.swift.

public enum PieceColor: Int, Sendable, Hashable, CaseIterable {
    case white = 0
    case black = 1

    public var opposite: PieceColor { self == .white ? .black : .white }
    public var name: String { self == .white ? "White" : "Black" }

    /// The color as the Rust engine names it: "white" or "black".
    init?(key: String) {
        switch key {
        case "white": self = .white
        case "black": self = .black
        default: return nil
        }
    }
}

public enum PieceKind: Int, Sendable, Hashable, CaseIterable {
    case pawn, knight, bishop, rook, queen, king

    /// The kind as the Rust engine names it: "pawn", "knight" and so on.
    init?(key: String) {
        guard let kind = PieceKind.allCases.first(where: { $0.name == key }) else { return nil }
        self = kind
    }

    /// Material value in centipawns. The king has no material value.
    public var value: Int {
        switch self {
        case .pawn: return 100
        case .knight: return 300
        case .bishop: return 300
        case .rook: return 500
        case .queen: return 900
        case .king: return 0
        }
    }

    /// Value used to order attackers and in exchanges, where the king counts as priceless.
    var exchangeValue: Int { self == .king ? 10_000 : value }

    public var name: String {
        switch self {
        case .pawn: return "pawn"
        case .knight: return "knight"
        case .bishop: return "bishop"
        case .rook: return "rook"
        case .queen: return "queen"
        case .king: return "king"
        }
    }

    /// Letter used in standard algebraic notation (empty for pawns).
    public var sanLetter: String {
        switch self {
        case .pawn: return ""
        case .knight: return "N"
        case .bishop: return "B"
        case .rook: return "R"
        case .queen: return "Q"
        case .king: return "K"
        }
    }

    var fenLetter: Character {
        switch self {
        case .pawn: return "p"
        case .knight: return "n"
        case .bishop: return "b"
        case .rook: return "r"
        case .queen: return "q"
        case .king: return "k"
        }
    }
}

public struct Piece: Hashable, Sendable {
    public let kind: PieceKind
    public let color: PieceColor

    public init(_ kind: PieceKind, _ color: PieceColor) {
        self.kind = kind
        self.color = color
    }

    init?(fenLetter: Character) {
        let lower = Character(fenLetter.lowercased())
        guard let kind = PieceKind.allCases.first(where: { $0.fenLetter == lower }) else { return nil }
        self.init(kind, fenLetter.isUppercase ? .white : .black)
    }

    var fenLetter: Character {
        color == .white ? Character(kind.fenLetter.uppercased()) : kind.fenLetter
    }

    /// Solid chess glyph, forced to text presentation so it never renders as an emoji.
    public var glyph: String {
        let base: String
        switch kind {
        case .king: base = "\u{265A}"
        case .queen: base = "\u{265B}"
        case .rook: base = "\u{265C}"
        case .bishop: base = "\u{265D}"
        case .knight: base = "\u{265E}"
        case .pawn: base = "\u{265F}"
        }
        return base + "\u{FE0E}"
    }

    /// "White's knight", used in explanations.
    public var label: String { "\(color.name)'s \(kind.name)" }
}

/// Squares are numbered 0...63: a1 = 0, h1 = 7, a8 = 56, h8 = 63.
public enum Sq {
    public static func file(_ s: Int) -> Int { s & 7 }
    public static func rank(_ s: Int) -> Int { s >> 3 }

    public static func make(_ file: Int, _ rank: Int) -> Int? {
        guard (0..<8).contains(file), (0..<8).contains(rank) else { return nil }
        return rank * 8 + file
    }

    public static func fileLetter(_ s: Int) -> String {
        ["a", "b", "c", "d", "e", "f", "g", "h"][file(s)]
    }

    public static func name(_ s: Int) -> String {
        fileLetter(s) + String(rank(s) + 1)
    }

    public static func parse(_ text: String) -> Int? {
        let chars = Array(text.lowercased())
        guard chars.count == 2,
            let f = chars[0].asciiValue, let r = chars[1].wholeNumberValue,
            f >= 97, f <= 104, (1...8).contains(r)
        else { return nil }
        return make(Int(f) - 97, r - 1)
    }
}

public struct Move: Hashable, Sendable {
    public let from: Int
    public let to: Int
    public let promotion: PieceKind?
    public let isCastle: Bool
    public let isEnPassant: Bool

    public init(from: Int, to: Int, promotion: PieceKind? = nil, isCastle: Bool = false, isEnPassant: Bool = false) {
        self.from = from
        self.to = to
        self.promotion = promotion
        self.isCastle = isCastle
        self.isEnPassant = isEnPassant
    }

    /// Long algebraic form, for example "e2e4" or "e7e8q".
    public var uci: String {
        Sq.name(from) + Sq.name(to) + (promotion.map { String($0.fenLetter) } ?? "")
    }
}
