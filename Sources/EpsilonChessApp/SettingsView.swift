import ChessCore
import SwiftUI

/// Epsilon Chess → Settings… (⌘,)
struct SettingsView: View {
    #if os(macOS)
    @State private var previewVoice: CommentaryVoice?
    @AppStorage("commentaryFrequency") private var frequency = CommentaryFrequency.balanced.rawValue
    @AppStorage("automaticCommentary") private var automaticCommentary = true
    #endif
    @Bindable var settings: AppSettings
    @Bindable private var learnedBook = LearnedOpeningBookStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var customMinutes = "5"
    @State private var customIncrement = "0"

    var body: some View {
        TabView {
            appearance
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
            game
                .tabItem { Label("Game", systemImage: "flag.checkered") }
            computer
                .tabItem { Label("Computer", systemImage: "cpu") }
            #if os(macOS)
            Form {
                Section("Board") {
                    Toggle("Move sounds", isOn: $settings.soundsEnabled)
                    Slider(value: $settings.moveVolume, in: 0...1) { Text("Move volume") }
                        .disabled(!settings.soundsEnabled)
                    Button("Preview move sound") {
                        ChessSoundEffects.shared.play(.move, volume: settings.moveVolume)
                    }
                    .disabled(!settings.soundsEnabled || settings.moveVolume == 0)
                }
                Section("GM Commentary") {
                    Toggle("Start GM Commentary automatically", isOn: $automaticCommentary)
                    Picker("Commentary frequency", selection: $frequency) {
                        ForEach(CommentaryFrequency.allCases, id: \.rawValue) { option in
                            Text(option.rawValue).tag(option.rawValue)
                        }
                    }
                    Button("Preview GM Commentary") {
                        previewVoice?.stop()
                        let voice = CommentaryVoice {}
                        previewVoice = voice
                        voice.preview()
                    }
                    .onDisappear {
                        previewVoice?.stop()
                        previewVoice = nil
                    }
                    Text(
                        "Hear key moments in casual games against the computer and in engine matches. Use Game → Commentary for captions or to stop for this game."
                    )
                    .font(.footnote).foregroundStyle(.secondary)
                }
                GameAudioControls()
            }
            .formStyle(.grouped)
            .tabItem { Label("Sound", systemImage: "speaker.wave.2") }
            #endif
        }
        #if os(macOS)
        .frame(width: 600, height: 560)
        #else
        .frame(maxWidth: horizontalSizeClass == .compact ? .infinity : 640)
        .frame(minHeight: 560)
        .padding(.vertical, 12)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
        #endif
    }

    private var appearance: some View {
        Form {
            #if os(macOS)
            Picker("Theme", selection: $settings.appTheme) {
                ForEach(AppTheme.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            #endif
            Picker("Appearance", selection: $settings.appearanceMode) {
                ForEach(AppearanceMode.allCases) { mode in Text(mode.name).tag(mode) }
            }
            Picker("Pieces", selection: $settings.pieceStyle) {
                ForEach(PieceStyle.allCases) { Text($0.name).tag($0) }
            }
            Picker("Board material", selection: $settings.boardTheme) {
                ForEach(BoardTheme.allCases) { Text($0.name).tag($0) }
            }
            Picker("Perspective", selection: $settings.boardPerspective) {
                ForEach(BoardPerspective.allCases) { Text($0.name).tag($0) }
            }
            Preview(style: settings.pieceStyle, theme: settings.boardTheme)
                .frame(height: 64)
                .accessibilityLabel(
                    "Preview of \(settings.pieceStyle.name) pieces on the \(settings.boardTheme.name) board")
            Toggle("Show coordinates", isOn: $settings.showCoordinates)
            Toggle("Live move evaluations", isOn: $settings.liveQuality)
            Toggle("Show legal moves", isOn: $settings.showLegalMoves)
            Toggle("Highlight the last move", isOn: $settings.highlightLastMove)
        }
        .formStyle(.grouped)
    }

    private var game: some View {
        Form {
            Picker(
                "Time control for new games",
                selection: Binding(
                    get: { settings.timeControl },
                    set: { settings.timeControl = $0 }
                )
            ) {
                Text("Untimed").tag(TimeControl?.none)
                ForEach(TimeControl.presets, id: \.self) { tc in
                    Text("\(tc.category) \(tc.label)").tag(TimeControl?.some(tc))
                }
                if let selected = settings.timeControl, !TimeControl.presets.contains(selected) {
                    Text("Custom \(selected.label)").tag(TimeControl?.some(selected))
                }
            }
            // The custom control is validated before it can replace the selected preset.
            Section("Custom time control") {
                TextField("Starting time (minutes)", text: $customMinutes)
                TextField("Increment (seconds)", text: $customIncrement)
                Button("Use Custom Time Control") {
                    guard let customTimeControl else { return }
                    settings.timeControl = customTimeControl
                }
                .disabled(customTimeControl == nil)
                Text("Starting time: 0.1–180 minutes. Increment: 0–180 seconds.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .onAppear {
                if let current = settings.timeControl {
                    customMinutes = String(current.minutes)
                    customIncrement = String(current.increment)
                }
            }
            #if !os(macOS)
            Section("Sound") {
                Toggle("Sound effects", isOn: $settings.soundsEnabled)
                Text("Subtle audio cues for moves, captures, check and checkmate. Sounds play on this device only.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            #endif
            Toggle("Always promote to a queen", isOn: $settings.autoQueen)
            Toggle("Confirm every move", isOn: $settings.confirmMove)
            Toggle("Allow takebacks", isOn: $settings.allowTakebacks)
            Text(
                "Undo and redo moves against the computer or with two players. Undo also restores both clocks. Rated and online games never allow it."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            Toggle("Enable premoves", isOn: $settings.enablePremoves)
            Text(
                "Queue up to five moves during the computer’s turn. Each automatic move costs 0.1 seconds. Right-click to clear the queue. An illegal move cancels the rest."
            )
            .font(.footnote).foregroundStyle(.secondary)
            Toggle("Ask before resigning", isOn: $settings.confirmResign)
            Toggle("Explain the computer's moves", isOn: $settings.showExplanations)
            Picker("Analysis sensitivity", selection: $settings.analysisSensitivity) {
                ForEach(AnalysisSensitivity.allCases) { level in
                    Text(level.name).tag(level)
                }
            }
            Text(
                "Controls the pawn-loss thresholds for inaccuracy, mistake and blunder labels. Mate scores and unavailable evaluations remain unrated."
            )
            .font(.footnote).foregroundStyle(.secondary)
            Toggle("Computer plays from its opening book", isOn: $settings.useOpeningBook)
            Section("Learned opening book") {
                Toggle("Learn and use moves from my local games", isOn: $settings.learnOpeningMoves)
                Text(
                    "\(learnedBook.learnedPositionCount) positions · \(learnedBook.learnedMoveCount) recorded moves. Stored only on this device."
                )
                .font(.footnote).foregroundStyle(.secondary)
                Button("Reset Learned Opening Book", role: .destructive) {
                    learnedBook.reset()
                }
                .disabled(LearnedOpeningBookStore.shared.learnedPositionCount == 0)
            }
            HStack {
                Spacer()
                Button("Restore Defaults") { settings.restoreDefaults() }
            }
        }
        .formStyle(.grouped)
    }

    private var customTimeControl: TimeControl? {
        guard let minutes = Double(customMinutes),
            let increment = Double(customIncrement)
        else { return nil }
        return TimeControl.validated(minutes: minutes, increment: increment)
    }
    private var computer: some View {
        Form {
            #if os(macOS)
            EloPicker(limit: $settings.eloLimit)
            StockfishInstall(path: $settings.externalEnginePath)
            Picker("Engine", selection: $settings.engineChoice) {
                ForEach(EngineChoice.allCases) { choice in
                    Text(choice.name).tag(choice)
                }
            }
            if settings.engineChoice == .epsilon {
                playingStylePicker
            }
            if settings.engineChoice != .epsilon {
                if settings.engineChoice == .neural {
                    Text(
                        "Choose the separately built epsilon-neural executable. This shares the external UCI path. If v1 is unavailable, play falls back to classical Epsilon. Neural lines have no Procedure trace."
                    )
                    .font(.footnote)
                }
                EngineFileRow(title: "external engine", path: $settings.externalEnginePath)
                Picker("Principal variations", selection: $settings.multiPVLines) {
                    ForEach(1...5, id: \.self) { count in
                        Text(count == 1 ? "1 line" : "\(count) lines").tag(count)
                    }
                }
                Text(
                    "Requests up to five ranked analysis lines from UCI engines that support MultiPV. Engines without support continue with one line."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                Text(
                    "Choose a UCI-compatible engine executable. The selected engine is used for play, hints and game analysis. Epsilon Engine remains available as the default."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            #else
            playingStylePicker
            Text("Epsilon Engine is used on iPhone and iPad. External executable engines are supported on macOS.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            #endif
            Picker("Thinking time (untimed games)", selection: $settings.thinkingTime) {
                ForEach(AppSettings.thinkingTimes, id: \.self) { t in
                    Text(t < 1 ? "\(Int(t * 1000)) ms" : "\(t == t.rounded() ? String(Int(t)) : String(t)) s").tag(t)
                }
            }
            Text(
                "In timed games the computer plans its time from its own clock. Longer thinking makes it stronger in untimed games."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private var playingStylePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Playing style", selection: $settings.playingStyle) {
                ForEach(EnginePlayingStyle.allCases) { style in
                    Text(style.name).tag(style)
                }
            }
            Text(settings.playingStyle.explanation + " Profiles are qualitative; no Elo guarantee is implied.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// A strip of squares showing one of each piece in the chosen style.
    private struct Preview: View {
        let style: PieceStyle
        let theme: BoardTheme

        var body: some View {
            GeometryReader { geo in
                let cell = min(geo.size.height, geo.size.width / 8)
                let pieces: [Piece] = [
                    Piece(.king, .white), Piece(.queen, .black), Piece(.rook, .white), Piece(.bishop, .black),
                    Piece(.knight, .white), Piece(.pawn, .black), Piece(.pawn, .white), Piece(.knight, .black),
                ]
                HStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { i in
                        ZStack {
                            Rectangle().fill(i % 2 == 0 ? theme.light : theme.dark)
                            PieceView(piece: pieces[i], style: style, size: cell)
                        }
                        .frame(width: cell, height: cell)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .frame(maxWidth: .infinity)
            }
        }
    }
}
