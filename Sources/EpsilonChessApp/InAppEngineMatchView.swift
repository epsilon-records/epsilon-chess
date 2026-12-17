import SwiftUI

struct InAppEngineMatchView: View {
    @Bindable var model: GameModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EngineMatchSettings
    @State private var validationError: String?

    init(model: GameModel) {
        self.model = model
        _draft = State(initialValue: model.preferredEngineMatchSettings)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("First engine") {
                    enginePicker("Engine", side: $draft.firstEngine)
                }
                Section("Second engine") {
                    enginePicker("Engine", side: $draft.secondEngine)
                }
                Section("Match format") {
                    Stepper("Games: \(draft.games)", value: $draft.games, in: 2...20, step: 2)
                    Picker("First engine starts as", selection: $draft.firstEngineStartsWhite) {
                        Text("White").tag(true)
                        Text("Black").tag(false)
                    }
                    Picker("Base time", selection: $draft.minutes) {
                        Text("1 minute").tag(1.0)
                        Text("3 minutes").tag(3.0)
                        Text("5 minutes").tag(5.0)
                        Text("10 minutes").tag(10.0)
                        Text("15 minutes").tag(15.0)
                    }
                    Stepper(value: $draft.increment, in: 0...30, step: 1) {
                        Text("Increment: \(draft.increment, specifier: "%.0f") sec")
                    }
                    Toggle("Use opening book", isOn: $draft.useOpeningBook)
                }
                if let validationError {
                    Section {
                        Text(validationError).foregroundStyle(.red)
                    }
                }
                Section {
                    Button("Start engine match") {
                        if model.startEngineMatch(draft) {
                            dismiss()
                        } else {
                            validationError = model.engineMatchError
                        }
                    }
                    .disabled(model.isEngineMatchRunning)
                }
                if !model.engineMatchReports.isEmpty {
                    Section("Recent match reports") {
                        ForEach(model.engineMatchReports.prefix(5)) { report in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(report.settings.firstEngine.name) vs \(report.settings.secondEngine.name)")
                                    .font(.subheadline.weight(.semibold))
                                Text("\(report.firstEngineWins)–\(report.secondEngineWins)–\(report.draws) · \(report.firstEnginePoints, specifier: "%.1f")–\(report.secondEnginePoints, specifier: "%.1f") points")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(report.completedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
            .navigationTitle("Engine vs Engine")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 400, minHeight: 480)
        .onAppear {
            #if !os(macOS)
            if draft.firstEngine.choice == .external { draft.firstEngine.choice = .epsilon }
            if draft.secondEngine.choice == .external { draft.secondEngine.choice = .epsilon }
            #endif
        }
    }

    @ViewBuilder
    private func enginePicker(_ title: String, side: Binding<EngineMatchSide>) -> some View {
        Picker(title, selection: side.choice) {
            Text("Epsilon Engine").tag(EngineChoice.epsilon)
            #if os(macOS)
            Text("External UCI engine").tag(EngineChoice.external)
            #endif
        }
        if side.wrappedValue.choice == .external {
            TextField("Executable path", text: side.executablePath)
                .font(.system(.caption, design: .monospaced))
            Text("Choose an executable UCI-compatible engine. Each search runs in its own process.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
