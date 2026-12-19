import Foundation

public struct MoveQuality: Decodable, Equatable, Sendable {
    public let label: String
    public let loss: Int?
    public internal(set) var moment: String? = nil

    public var symbol: String { Self.symbol(for: label) }

    public static func symbol(for label: String) -> String {
        switch label {
        case "Book": return "▤"
        case "Brilliant": return "!!"
        case "Great": return "!"
        case "Best": return "★"
        case "Excellent": return "✓✓"
        case "Good": return "✓"
        case "Inaccuracy": return "?!"
        case "Mistake": return "?"
        case "Blunder": return "??"
        default: return ""
        }
    }

    public var explanation: String {
        if label == "Book" { return "Book · Verified in the Lichess opening database" }
        if label == "Brilliant" { return "Brilliant · Forced queen sacrifice followed by mate" }
        if label == "Great" { return "Great · Only move avoiding forced mate at depth 3" }
        guard let loss else { return label }
        return "\(label) · Epsilon depth 3 · \(loss) adjusted cp lost versus best"
    }

    public static func diameter(cell: CGFloat) -> CGFloat {
        min(cell * 0.48, max(18, cell * 0.36))
    }
}

/// A ticket belongs to a single incarnation of a ply, even after undo/replay.
public struct QualityHistory: Sendable {
    private var tickets: [Int: UUID] = [:]
    public private(set) var results: [Int: MoveQuality] = [:]

    public init() {}

    public static func permitted(enabled: Bool, competitive: Bool, postGameReview: Bool) -> Bool {
        enabled && (!competitive || postGameReview)
    }

    public mutating func begin(_ ply: Int) -> UUID {
        let ticket = UUID()
        tickets[ply] = ticket
        return ticket
    }

    public mutating func finish(_ quality: MoveQuality?, ply: Int, ticket: UUID) {
        guard tickets[ply] == ticket else { return }
        tickets[ply] = nil
        results[ply] = quality
    }

    public mutating func cancelPending() { tickets.removeAll() }

    public mutating func rewind(to ply: Int) {
        tickets = tickets.filter { $0.key <= ply }
        results = results.filter { $0.key <= ply }
    }
}
