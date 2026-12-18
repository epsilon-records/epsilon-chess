import ChessCore
import SwiftUI

/// The fixed live classifier in engine/src/quality.rs is separate from Game Analysis.
enum MoveLegend {
    static let entries: [(label: String, meaning: String)] = [
        ("Book", "Found in the Lichess opening database."),
        ("Brilliant", "A best move offering the queen without capturing. Every reply takes it and allows mate in one."),
        ("Great", "Only move avoiding forced mate while holding at least equality."),
        ("Best", "Matches the highest engine score."),
        ("Excellent", "Below best by 0–10 adjusted cp."),
        ("Good", "11–30 adjusted cp lost."),
        ("Inaccuracy", "31–79 adjusted cp lost."),
        ("Mistake", "80–199 adjusted cp lost."),
        ("Blunder", "At least 200 adjusted cp lost.")
    ]

    static func color(_ label: String) -> Color {
        switch label {
        case "Book": return Color(red: 0.39, green: 0.29, blue: 0.20)
        case "Brilliant": return Color(red: 0, green: 0.40, blue: 0.42)
        case "Great": return Color(red: 0.18, green: 0.33, blue: 0.68)
        case "Best": return Color(red: 0.10, green: 0.40, blue: 0.19)
        case "Excellent": return Color(red: 0.27, green: 0.42, blue: 0.12)
        case "Good": return Color(red: 0.28, green: 0.35, blue: 0.41)
        case "Inaccuracy": return Color(red: 0.55, green: 0.38, blue: 0)
        case "Mistake": return Color(red: 0.67, green: 0.25, blue: 0.02)
        case "Blunder": return Color(red: 0.71, green: 0.08, blue: 0.13)
        default: return .black
        }
    }

    static func accuracyNote(_ calibration: AccuracyCalibration?) -> String {
        calibration?.isUsable == true
            ? "Accuracy requires depth-4 Game Analysis with comparable numeric scores."
            : "Accuracy percentage unavailable. This build lacks matching calibration."
    }
}

struct QualityBadge: View {
    let label: String
    var diameter: CGFloat = 22

    var body: some View {
        Text(MoveQuality.symbol(for: label))
            .font(.system(size: diameter * 0.48, weight: .heavy))
            .minimumScaleFactor(0.7)
            .lineLimit(1)
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(MoveLegend.color(label), in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 1))
            .accessibilityLabel(label)
    }
}

struct MoveLegendView: View {
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), alignment: .leading)], spacing: 5) {
            ForEach(MoveLegend.entries, id: \.label) { entry in
                HStack(spacing: 4) {
                    QualityBadge(label: entry.label, diameter: 25)
                    Text(entry.label).font(.body)
                }
                .help(entry.meaning)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(MoveQuality.symbol(for: entry.label)) \(entry.label). \(entry.meaning)")
            }
        }
        DisclosureGroup("Move quality legend · details") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Live badges compare moves at depth 3. One pawn is 100 centipawns (cp). Numeric scores are capped at ±1,000 cp and mates count as ±1,300 cp.")
                ForEach(MoveLegend.entries, id: \.label) { entry in
                    HStack(alignment: .top) {
                        QualityBadge(label: entry.label).accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            Text(entry.label).bold()
                            Text(entry.meaning)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(entry.label), \(MoveQuality.symbol(for: entry.label)). \(entry.meaning)")
                }
                Text("A blank move has no live rating. Game Analysis uses separate sensitivity settings.")
                Text(MoveLegend.accuracyNote(.current)).bold()
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
        }
    }
}
