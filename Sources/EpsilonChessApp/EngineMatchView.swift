import SwiftUI

struct EngineMatchView: View {
    @Bindable var model: GameModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: EngineMatchSettings
    @State private var validationError: String?
    /// Counts presses of Start Match. Zero means no check is under way.
    @State private var startRequest = 0
    @State private var catalogue = false

    init(model: GameModel) {
        self.model = model
        _draft = State(initialValue: model.engineMatchDraft)
    }

    var body: some View {
        NavigationStack {
            Form {
                #if os(macOS)
                Button("Download Engines…") { catalogue = true }
                    .sheet(isPresented: $catalogue) { EngineCatalogue(draft: $draft) }
                #endif
                Section("Game 1 · White") {
                    enginePicker("White", side: $draft.firstEngine)
                }
                Section("Game 1 · Black") {
                    enginePicker("Black", side: $draft.secondEngine)
                }
                Section("Match format") {
                    #if os(macOS)
                    if draft.includesEpsilon {
                        EloPicker(limit: $draft.eloLimit, forMatch: true)
                    }
                    #endif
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
                    Toggle(
                        "Pause after each game",
                        isOn: Binding(
                            get: { draft.pauseAfterGame == true },
                            set: { draft.pauseAfterGame = $0 }
                        ))
                    Text("Review the final position and moves, then choose Next Game to continue.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Local Epsilon self-play") {
                    Toggle(
                        "Learn from completed games",
                        isOn: Binding(
                            get: { model.lessons.enabled }, set: { model.enableLessons($0) }
                        )
                    )
                    .disabled(model.isEngineMatchRunning)
                    Text(
                        "Only Epsilon vs Epsilon. For each side’s first move, the largest excess of draws and losses over wins triggers a fresh search if the opening book suggests that move. Results don’t prove a mistake."
                    )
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
                                Text(
                                    "\(report.firstEngineWins)–\(report.secondEngineWins)–\(report.draws) · \(report.firstEnginePoints, specifier: "%.1f")–\(report.secondEnginePoints, specifier: "%.1f") points"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                if let limit = report.settings.effectiveEloLimit {
                                    Text("Epsilon ≈ \(String(limit)) Elo (uncalibrated)").font(.caption)
                                }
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
            .disabled(startRequest > 0)
            .navigationTitle("Computer vs Computer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start Match") { startRequest += 1 }
                        .disabled(model.isEngineMatchRunning || startRequest > 0)
                }
            }
            // Closing the sheet cancels the check, so the match cannot start afterwards.
            .task(id: startRequest) {
                guard startRequest > 0 else { return }
                await start()
                startRequest = 0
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

    private func start() async {
        validationError = nil
        #if os(macOS)
        do {
            if draft.firstEngine.choice == .external {
                draft.firstEngine.reportedName = try await EngineCheck.name(path: draft.firstEngine.executablePath)
            }
        } catch {
            if !Task.isCancelled { validationError = "White: \(error.localizedDescription)" }
            return
        }
        do {
            if draft.secondEngine.choice == .external {
                draft.secondEngine.reportedName = try await EngineCheck.name(path: draft.secondEngine.executablePath)
            }
        } catch {
            if !Task.isCancelled { validationError = "Black: \(error.localizedDescription)" }
            return
        }
        #endif
        guard !Task.isCancelled, model.permitsMatchStart(confirm: confirmGameReplacement) else { return }
        if model.startEngineMatch(draft) {
            dismiss()
        } else {
            validationError = model.engineMatchError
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
        #if os(macOS)
        if side.wrappedValue.choice == .external {
            EngineFileRow(
                title: "\(title) engine",
                path: Binding(
                    get: { side.wrappedValue.executablePath }, set: { side.wrappedValue.use($0) }
                ))
        }
        #endif
    }
}
