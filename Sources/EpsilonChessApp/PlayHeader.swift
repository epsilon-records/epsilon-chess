import ChessCore
import SwiftUI

#if os(macOS)
struct TournamentFace: View {
    let color: PieceColor
    let title: String
    let seconds: Double
    let running: Bool
    let expired: Bool

    var status: String {
        if expired { return "Out of time" }
        let state = running ? "Running" : "Stopped"
        return seconds < 10 ? state + ", low time" : state
    }

    private var urgent: Bool { seconds < 10 || expired }

    var inkFill: Color {
        if urgent { return PlayInk.coral }
        return running ? PlayInk.mint : PlayInk.paper
    }

    var body: some View {
        let ink = AppSettings.shared.usesInk
        HStack(spacing: 5) {
            Circle().fill(color == .white ? Color.white : Color.black)
                .overlay(Circle().strokeBorder(.gray, lineWidth: 1))
                .frame(width: 10, height: 10)
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 0)
            if urgent {
                Image(systemName: expired ? "flag.fill" : "exclamationmark.triangle.fill")
            }
            Text(ClockView.format(seconds))
                .font(.system(size: 22, weight: ink ? .black : .semibold, design: .rounded).monospacedDigit())
                .fixedSize().layoutPriority(1)
        }
        .padding(.horizontal, 9)
        .frame(width: 174, height: 34)
        .foregroundStyle(ink ? PlayInk.black : (running || expired ? Color.white : Color.primary))
        .background {
            if ink {
                Color.clear.inkCard(inkFill)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(
                        expired || (urgent && running)
                            ? Color(red: 0.69, green: 0.16, blue: 0.13)
                            : running ? Color(red: 0.07, green: 0.39, blue: 0.31) : Color.primary.opacity(0.06))
            }
        }
        .overlay(alignment: .bottom) {
            if running {
                Capsule().fill(ink ? PlayInk.black : Color.white)
                    .frame(width: 30, height: 2).padding(.bottom, ink ? 4 : 2)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(color.name) clock, \(title)")
        .accessibilityValue("\(ClockView.format(seconds)), \(status)")
        .help("\(title) · \(status)")
    }
}

struct OpeningHeading: View {
    let model: GameModel

    var body: some View {
        let opening = model.record.opening
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Opening", systemImage: "book")
                Spacer()
                if let opening { Text(opening.eco).monospacedDigit() }
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            if let opening {
                Text(opening.name)
                    .font(.system(size: 22, weight: .semibold, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Text(model.record.moves.isEmpty ? "Awaiting first moves" : "Unclassified")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
    }
}
#endif

/// Draw once across row gaps without taking space from either move column.
struct HistoryColumnRule: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(contrast == .increased ? 0.62 : 0.31))
            .frame(width: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// One numbered turn pairs White and Black. A Black-to-move FEN leaves the first White cell empty.
struct HistoryRows {
    let count: Int
    let blackStarts: Bool

    // A user entering the grid on a selected move may never hear its row number.
    static func spokenMove(number: Int, side: PieceColor, san: String, quality: MoveQuality?) -> String {
        let move = "Move \(number), \(side.name), \(san)"
        return quality.map { move + ", " + $0.explanation } ?? move
    }

    static let plyDefinition = "A ply is one move by one player."

    func reviewTitle(ply: Int, firstMove: Int) -> String {
        guard ply > 0 else { return "Starting position" }
        let index = ply - 1 + offset
        let side: PieceColor = index.isMultiple(of: 2) ? .white : .black
        return "\(side.name)’s move \(firstMove + index / 2)"
    }

    static func progressLabel(ply: Int, count: Int) -> String {
        let progress = ply == 0 ? "Starting position" : "Historical position"
        return "\(progress), \(ply) of \(count) \(count == 1 ? "ply" : "plies"). \(plyDefinition)"
    }

    private var offset: Int { blackStarts ? 1 : 0 }
    var turns: Int { count == 0 ? 0 : (count + offset + 1) / 2 }
    func turn(for ply: Int) -> Int { max(0, ply - 1 + offset) / 2 }

    static let height: CGFloat = 34
    static let spacing: CGFloat = 3

    // Only balance columns once both are full and scrolling is unavoidable.
    func columns(in size: CGSize) -> [Range<Int>] {
        guard size.width >= 200 else { return [0..<turns] }
        let capacity = max(1, Int((size.height + Self.spacing) / (Self.height + Self.spacing)))
        let split = min(turns, max(capacity, (turns + 1) / 2))
        return [0..<split, split..<turns]
    }

    func ply(turn: Int, side: PieceColor) -> Int? {
        let index = 2 * turn + (side == .white ? 1 : 2) - offset
        return index > 0 && index <= count ? index : nil
    }
}
