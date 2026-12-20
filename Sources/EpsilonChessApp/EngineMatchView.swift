import SwiftUI

struct EngineMatchView: View {
    @Bindable var model: GameModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EngineMatchSettings
    @State private var validationError: String?

    init(model: GameModel) {
        self.model = model
        var settings = model.preferredEngineMatchSettings
        if !settings.firstEngineStartsWhite {
            let white = settings.secondEngine
            settings.secondEngine = settings.firstEngine
            settings.firstEngine = white
            settings.firstEngineStartsWhite = true
        }
        _draft = State(initialValue: settings)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Game 1 · White") {
                    enginePicker("White", side: $draft.firstEngine)
                }
                Section("Game 1 · Black") {
                    enginePicker("Black", side: $draft.secondEngine)
                }
                Section("Match format") {
                    Stepper("Games: \(draft.games)", value: $draft.games, in: 2...20, step: 2)
                    Text("Colors swap each game. Both sides can use Epsilon or the same UCI executable.")
                        .font(.caption)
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
                Section("Local Epsilon self-play") {
                    Toggle("Learn from completed games", isOn: Binding(
                        get: { model.lessons.enabled }, set: { model.enableLessons($0) }
                    ))
                    .disabled(model.isEngineMatchRunning)
                    Text("Only Epsilon vs Epsilon. For each side’s first move, the largest excess of draws and losses over wins triggers a fresh search if the opening book suggests that move. Results don’t prove a mistake.")
                        .font(.caption)
                    Text("Stored games: \(model.lessons.games.count) of 200")
                    if let latest = model.lessons.games.first {
                        Text("Latest: \(latest.summary)").font(.caption)
                        Text(model.lessons.preview).font(.caption)
                        Button("Reset self-play lessons", role: .destructive) { model.resetLessons() }
                            .disabled(model.isEngineMatchRunning)
                    }
                }
                if let validationError {
                    Section {
                        Text(validationError).foregroundStyle(.red)
                    }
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
            .formStyle(.grouped)
            .navigationTitle("Computer vs Computer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start Match") {
                        guard model.permitsMatchStart(confirm: confirmGameReplacement) else { return }
                        if model.startEngineMatch(draft) {
                            dismiss()
                        } else {
                            validationError = model.engineMatchError
                        }
                    }
                    .disabled(model.isEngineMatchRunning)
                }
            }
        }
        .frame(minWidth: 480, minHeight: 560)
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
