import ChessCore
import Foundation

struct Reasoning {
    let side: PieceColor

    func scores(_ reading: PositionReading) -> String {
        func cp(_ value: Int) -> String {
            let n = side == .white ? value : -value
            return n > 0 ? "+\(n)" : String(n)
        }
        return "Position \(cp(reading.position)) cp · Material \(cp(reading.material)) cp"
    }

    func outlook(_ reading: PositionReading) -> String {
        let white = side == .white
        let strength = white ? reading.whiteStrength : reading.blackStrength
        let danger = white ? reading.whiteTarget : reading.blackTarget
        let pressure = white ? reading.blackTarget : reading.whiteTarget
        let opposition = white ? reading.blackStrength : reading.whiteStrength
        var lines = [String]()
        if let strength {
            lines.append("\(side.name)’s strength is \(strength).")
        } else if let opposition {
            lines.append("\(side.name) faces \(side.opposite.name)’s advantage in \(opposition).")
        } else {
            lines.append("Neither side has a clear positional edge.")
        }
        if let danger { lines.append("\(side.name)’s \(danger) is under attack.") }
        if let pressure { lines.append("\(side.name) attacks \(side.opposite.name)’s \(pressure).") }
        if let plan = white ? reading.whiteMinorPlan : reading.blackMinorPlan { lines.append(plan) }
        return lines.joined(separator: " ")
    }

    // Procedure scores have one decimal, UCI scores two and no leading plus.
    func search(_ raw: String?, mover: PieceColor) -> String? {
        guard let raw else { return nil }
        if let number = Double(raw), number.isFinite {
            let magnitude = raw.drop(while: { $0 == "+" || $0 == "-" })
            if number == 0 { return String(magnitude) }
            return ((number > 0) == (side == mover) ? "+" : "-") + magnitude
        }
        for prefix in ["mate in ", "mated in "] where raw.hasPrefix(prefix) {
            guard let count = UInt(raw.dropFirst(prefix.count)) else { return nil }
            let winning = (prefix == "mate in ") == (mover == side)
            return (winning ? "mate in " : "mated in ") + String(count)
        }
        return raw.lowercased() == "draw" ? "Draw" : nil
    }

    // Procedure repeats scores in verification, comparisons and forced lines.
    // Leave SAN, exchange amounts and other numbers in the trace untouched.
    func trace(_ text: String, mover: PieceColor) -> String {
        text.replacing(#/(?:[+-]\d+\.\d+|\bmated? in \d+)\b/#) { match in
            let raw = String(match.output)
            if raw.hasPrefix("mate") {
                let winner = raw.hasPrefix("mated") ? mover.opposite : mover
                return "mate in \(raw.drop(while: { !$0.isNumber })) for \(winner.name)"
            }
            return search(raw, mover: mover) ?? raw
        }
    }
}
