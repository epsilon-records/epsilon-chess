import SwiftUI

struct EloPicker: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Picker("Epsilon Elo limit", selection: $settings.eloLimit) {
            Text("Off").tag(Int?.none)
            ForEach(Array(stride(from: 1000, through: 2400, by: 100)), id: \.self) { elo in
                Text("≈ \(String(elo))").tag(Optional(elo))
            }
        }
        Text("Approximate, uncalibrated strength for play and matches. A limit overrides style-based move selection for Epsilon only.")
            .font(.caption).foregroundStyle(.secondary)
    }
}
