#if os(macOS)
import SwiftUI

struct GMSetupControls: View {
    let model: GameModel

    var body: some View {
        let setup = model.gm.setup
        if let tier = setup.tier {
            VStack(alignment: .leading, spacing: 6) {
                switch setup.phase {
                case .idle:
                    Button("Enable AI Coaching…") { setup.review() }
                        .accessibilityLabel("Enable AI Coaching")
                        .accessibilityIdentifier("gm.enable")
                        .help("Review download size and disk requirements before installing")
                    Text("Uses \(tier.title) locally when available. Epsilon can always answer offline.")
                        .font(.caption).foregroundStyle(.secondary)
                case .consent, .failed, .working:
                    GMSetupCard(tier: tier, phase: setup.phase, approve: { setup.approve(model) },
                                retry: { setup.review() }, cancel: { setup.cancel() })
                case .ready:
                    Label("\(tier.title) ready on this Mac", systemImage: "checkmark.circle")
                        .font(.caption)
                    Button("Check setup again…") { setup.review() }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Epsilon answers offline. Local AI requires macOS 14 and at least 8 GiB of memory.")
                .font(.caption)
        }
    }
}

struct GMSetupCard: View {
    let tier: GMTier
    let phase: GMSetup.Phase
    let approve: () -> Void
    let retry: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("AI Coaching on this Mac", systemImage: "desktopcomputer").font(.headline)
            Text(tier.title).font(.title3.bold())
            switch phase {
            case .consent:
                Text("Epsilon will reuse or install and start Ollama, then download the model if needed.")
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    GridRow { Text("Ollama"); Text("239 MB") }
                    GridRow { Text("Model"); Text("About \(tier.downloadGB) GB") }
                    GridRow { Text("Free space"); Text("\(tier.diskGB) GB required").bold() }
                }
                .monospacedDigit()
                Text("Only setup needs internet access. Questions and positions stay on this Mac. No account or subscription.")
                    .font(.caption).foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading) { actions }
                }
            case .working(let progress):
                Text(progress.label)
                if let fraction = progress.fraction {
                    ProgressView(value: fraction)
                        .accessibilityLabel(progress.label)
                        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel(progress.label)
                }
                Button("Cancel setup", action: cancel)
                    .accessibilityIdentifier("gm.cancelSetup")
            case .failed(let reason):
                Text(reason)
                Text("You can still ask Epsilon offline.").foregroundStyle(.secondary)
                HStack {
                    Button("Retry setup…", action: retry)
                    Button("Close", action: cancel)
                }
            default: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var actions: some View {
        Button("Allow downloads", action: approve)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("gm.approve")
        Button("Cancel", action: cancel).accessibilityIdentifier("gm.decline")
    }
}
#endif
