import Foundation

/// A time control: starting time per player and an increment added after each move.
public struct TimeControl: Hashable, Sendable {
    public let minutes: Double
    public let increment: Double

    public init(minutes: Double, increment: Double = 0) {
        self.minutes = minutes
        self.increment = increment
    }

    /// Returns nil for values outside the supported custom-control range.
    /// Starting time is 0.1–180 minutes; increment is 0–180 seconds.
    public static func validated(minutes: Double, increment: Double) -> TimeControl? {
        guard minutes.isFinite, increment.isFinite,
              (0.1...180).contains(minutes), (0...180).contains(increment) else { return nil }
        return TimeControl(minutes: minutes, increment: increment)
    }

    public var seconds: Double { minutes * 60 }

    /// PGN TimeControl header value, expressed in seconds rather than minutes.
    public var pgnValue: String {
        func compact(_ value: Double) -> String {
            value.rounded() == value ? String(Int(value)) : String(value)
        }
        return "\(compact(seconds))+\(compact(increment))"
    }

    /// For example "3+2" or "½+0".
    public var label: String {
        let m = minutes == 0.5 ? "½" : (minutes == minutes.rounded() ? String(Int(minutes)) : String(minutes))
        let i = increment == increment.rounded() ? String(Int(increment)) : String(increment)
        return "\(m)+\(i)"
    }

    public var category: String {
        // The usual estimate: base time plus 40 moves of increment.
        let estimate = seconds + 40 * increment
        switch estimate {
        case ..<180: return "Bullet"
        case ..<600: return "Blitz"
        case ..<1800: return "Rapid"
        default: return "Classical"
        }
    }

    public static let presets: [TimeControl] = [
        TimeControl(minutes: 1), TimeControl(minutes: 2, increment: 1),
        TimeControl(minutes: 3), TimeControl(minutes: 3, increment: 2), TimeControl(minutes: 5), TimeControl(minutes: 5, increment: 3),
        TimeControl(minutes: 10), TimeControl(minutes: 10, increment: 5), TimeControl(minutes: 15, increment: 10),
        TimeControl(minutes: 30), TimeControl(minutes: 30, increment: 20),
    ]

    /// Seconds an engine should spend on its next move with `remaining` seconds left:
    /// a share of the clock plus most of the increment, never more than a sixth of what is left.
    public func engineBudget(remaining: Double) -> Double {
        let share = remaining / 30 + increment * 0.75
        return max(0.05, min(share, remaining / 6))
    }
}

extension Position {
    /// Whether `color` has enough material to checkmate with help from the other side:
    /// anything beyond a lone king, or king and one minor piece.
    public func hasMatingMaterial(_ color: PieceColor) -> Bool {
        let pieces = board.compactMap { $0 }.filter { $0.color == color && $0.kind != .king }
        if pieces.isEmpty { return false }
        if pieces.count == 1, pieces[0].kind == .knight || pieces[0].kind == .bishop { return false }
        return true
    }
}
