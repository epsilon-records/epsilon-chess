import SwiftUI

struct EloPicker: View {
    @Binding var limit: Int?
    var forMatch = false

    var body: some View {
        Picker("Epsilon Elo limit", selection: $limit) {
            Text("Off").tag(Int?.none)
            ForEach(Array(stride(from: 1000, through: 2400, by: 100)), id: \.self) { elo in
                Text("≈ \(String(elo))").tag(Optional(elo))
            }
        }
        Text(
            forMatch
                ? "Approximate, uncalibrated strength for this match only. Overrides Epsilon’s style-based move selection."
                : "Approximate, uncalibrated strength for play and the default for new matches. Overrides Epsilon’s style-based move selection."
        )
        .font(.caption).foregroundStyle(.secondary)
    }
}
