#if os(macOS)
import ChessCore
import SwiftUI

/// Captures retain chronological order in GameRecord. Only the display groups them.
struct CaptureFan {
    struct Group {
        let piece: Piece
        let count: Int
    }

    let groups: [Group]

    init(_ pieces: [Piece]) {
        let counts = Dictionary(grouping: pieces, by: \.kind)
        groups = PieceKind.allCases.compactMap { kind in
            guard let copies = counts[kind], let piece = copies.first else { return nil }
            return Group(piece: piece, count: copies.count)
        }
    }

    func label(for side: PieceColor) -> String {
        let types = groups.map { group in
            "\(group.count) \(group.piece.kind.name)" + (group.count == 1 ? "" : "s")
        }
        return "Captured by \(side.name): " + (types.isEmpty ? "none" : types.joined(separator: ", "))
    }

    struct Slot {
        let piece: Piece
        let center: CGFloat
        let size: CGFloat
    }

    func slots(width: CGFloat) -> [Slot] {
        guard !groups.isEmpty else { return [] }
        // Keep one full silhouette per type. Each extra copy exposes a little
        // over a third of a slot. Scale the entire fan before it reaches the rim.
        let overlapStep: CGFloat = 0.37
        let gap: CGFloat = 0.16
        let copies = groups.reduce(0) { $0 + $1.count - 1 }
        let units = CGFloat(groups.count) + CGFloat(copies) * overlapStep + CGFloat(groups.count - 1) * gap
        let size = min(43, max(0, width - 10) / units)
        var x = (width - units * size + size) / 2
        var slots = [Slot]()
        for group in groups {
            for index in 0..<group.count {
                if index > 0 { x += size * overlapStep }
                slots.append(Slot(piece: group.piece, center: x, size: size))
            }
            x += size * (1 + gap)
        }
        return slots
    }
}

struct CapturedPieces: View {
    let pieces: [Piece]
    let side: PieceColor

    var body: some View {
        let fan = CaptureFan(pieces)
        GeometryReader { area in
            let slots = fan.slots(width: area.size.width)
            ZStack(alignment: .topLeading) {
                ForEach(slots.indices, id: \.self) { index in
                    let slot = slots[index]
                    PieceView(piece: slot.piece, style: .classic, size: slot.size / 0.62)
                        .fixedSize()
                        // Outline the leading edge even against another identical silhouette.
                        .shadow(color: slot.piece.color == .white ? .black : .white, radius: 0.4, x: -1)
                        .position(x: slot.center, y: area.size.height / 2)
                }
            }
        }
        .frame(height: 62)
        .background(Color.gray.opacity(pieces.isEmpty ? 0 : 0.35), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fan.label(for: side))
    }
}
#endif
