import ChessCore
import SwiftUI
import Charts
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
func confirmGameReplacement() -> Bool {
    #if os(macOS)
    let alert = NSAlert()
    alert.messageText = "Replace the current game?"
    alert.informativeText = "You will lose the current game. To keep it, cancel and choose File → Save PGN."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Replace").hasDestructiveAction = true
    return alert.runModal() == .alertSecondButtonReturn
    #else
    return true
    #endif
}

@MainActor
func confirmDiscardMatch() -> Bool {
    #if os(macOS)
    let alert = NSAlert()
    alert.messageText = "Stop the match and resume your earlier game?"
    alert.informativeText = "The current match position will be discarded. Completed match games stay in the library."
    alert.addButton(withTitle: "Keep Playing")
    alert.addButton(withTitle: "Stop Match").hasDestructiveAction = true
    return alert.runModal() == .alertSecondButtonReturn
    #else
    return false
    #endif
}

extension GameModel {
    @MainActor
    func confirmReplacement() -> Bool {
        #if os(macOS)
        if hasEarlierSavedGame {
            let alert = NSAlert()
            alert.messageText = "Replace your earlier unfinished game?"
            alert.informativeText =
                "To resume the earlier game, cancel and reopen the app."
                + (isCurrentGameSaved
                    ? "" : " The game on the board is also unsaved. Choose File → Save PGN to keep it.")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Replace").hasDestructiveAction = true
            return alert.runModal() == .alertSecondButtonReturn
        }
        #endif
        return confirmGameReplacement()
    }
}

private extension UTType {
    static let gamePGN = UTType(filenameExtension: "pgn", conformingTo: .plainText) ?? .plainText
}

private struct TextExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .gamePGN] }
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
            let text = String(data: data, encoding: .utf8)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private enum EpsilonPalette {
    static let background = Color.clear
    static let panel = Color.clear
    static let elevated = Color.primary.opacity(0.045)
    static let amber = Color.accentColor
    static let muted = Color.secondary
}

struct ContentView: View {
    #if os(macOS)
    @AppStorage("automaticCommentary") private var automaticCommentary = true
    #endif
    @Bindable var model: GameModel
    @Bindable private var settings = AppSettings.shared
    @Environment(\.colorScheme) private var scheme
    private var ink: PlayInk { PlayInk(scheme: scheme) }

    @ViewBuilder private var panelBackground: some View {
        if settings.usesInk {
            Color.clear.inkCard(ink.panel, line: ink.line, depth: 0)
        } else {
            Rectangle().fill(.bar)
        }
    }

    #if os(macOS)
    // SwiftPM's unbundled debug executable has no Finder icon.
    @MainActor private static let gameIcon: NSImage = {
        #if DEBUG
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if let icon = NSImage(contentsOf: root.appendingPathComponent("Resources/AppIcon.png")) {
            return icon
        }
        #endif
        // Release tests can render the toolbar before NSApplication exists.
        return NSApp?.applicationIconImage ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }()

    @State private var dialogs = GameDialogs()
    @State private var showingSidebars = false
    #else
    @State private var showingNoteEditor = false
    #endif
    @State private var showingSettings = false
    @State private var showingAnalysis = false
    @State private var confirmingResign = false
    @State private var showingPGNImporter = false
    @State private var showingFENEditor = false
    @State private var showingRepertoire = false
    @State private var showingOpeningExplorer = false
    @State private var showingGameLibrary = false
    @State private var showingEngineMatch = false
    #if os(macOS)
    @State private var showingConsensus = false
    @State private var showingPractice = false
    @State private var editorSession: GameModel.EditorSession?
    @State private var showingEngineTournament = false
    @State private var showingEngineGallery = false
    #endif
    @State private var fenInput = Position.startFEN
    @State private var fenError: String?
    @State private var importError: String?
    @State private var exportError: String?
    @State private var showingFileExporter = false
    @State private var exportDocument = TextExportDocument(text: "")
    @State private var exportFilename = "game.pgn"
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        VStack(spacing: 0) {
            #if !os(macOS)
            header
            TimeoutBanner(model: model)
            #endif
            Divider()
            #if os(macOS)
            StorageWarning(model: model)
            GeometryReader { proxy in
                let captures = CaptureSummary(record: model.record, ply: model.reviewPly ?? model.record.moves.count)
                let available = CGSize(
                    width: proxy.size.width, height: max(0, proxy.size.height - GameColumns.headerHeight - 1))
                let columns = GameColumns(size: available)
                VStack(spacing: 0) {
                    HStack(spacing: columns.gap) {
                        header.frame(width: columns.panels == .split ? columns.history : 208)
                        capturedStrip(captures)
                        VStack(spacing: 3) {
                            gameActions
                            movePrompt
                            if columns.panels == .popover {
                                Button("Moves and reasoning", systemImage: "sidebar.left") { showingSidebars = true }
                                    .controlSize(.small)
                                    .popover(isPresented: $showingSidebars) {
                                        stackedPanels(height: 560).frame(width: 320)
                                    }
                            }
                        }
                        .frame(width: columns.panels == .split ? columns.reasoning : 208)
                    }
                    .frame(height: GameColumns.headerHeight)
                    .background(settings.usesInk ? ink.panel : .clear)
                    Divider().frame(height: 1)
                    HStack(alignment: .bottom, spacing: columns.gap) {
                        if columns.panels == .split {
                            historyPanel.frame(width: columns.history, height: available.height)
                        } else if columns.panels == .stacked {
                            stackedPanels(height: available.height).frame(width: columns.history)
                        }
                        BoardView(model: model, gridInset: 0, showingNoteEditor: $dialogs.positionNote)
                            .frame(width: columns.board, height: columns.board + BoardView.toolbarHeight)
                        if columns.panels == .split {
                            reasoningPanel.frame(width: columns.reasoning, height: available.height)
                        }
                    }
                    .frame(width: available.width, height: available.height, alignment: .bottom)
                }
            }
            .background(settings.usesInk ? ink.canvas : .clear)
            .onChange(of: model.gameID, initial: true) { _, _ in
                if model.permitsCommentary { model.commentary.startIfAutomatic() }
            }
            .onChange(of: automaticCommentary) { _, _ in
                model.commentary.automaticChanged(permitted: model.permitsCommentary)
            }
            .onChange(of: model.result == nil, initial: true) { _, active in
                GameAudio.shared.musicActive = active
            }
            .onChange(of: !model.isReviewing, initial: true) { _, visible in
                GameAudio.shared.gameVisible = visible
            }
            .onDisappear {
                GameAudio.shared.gameVisible = false
            }
            #else
            if horizontalSizeClass == .regular {
                HStack(alignment: .top, spacing: 8) {
                    VStack(spacing: 6) {
                        boardToolbar
                        playerStrip
                        openingLineBanner
                        BoardView(model: model, showingNoteEditor: $showingNoteEditor)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity)
                    SidePanel(model: model)
                        .frame(minWidth: 300, idealWidth: 360, maxWidth: 420)
                        .frame(maxHeight: .infinity)
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        boardToolbar
                        playerStrip
                        openingLineBanner
                        BoardView(model: model, showingNoteEditor: $showingNoteEditor)
                        SidePanel(model: model).frame(minHeight: 360)
                    }
                    .padding(8)
                }
            }
            #endif
        }
        #if os(macOS)
        .focusedSceneValue(\.boardModel, gameContext?.model)
        .focusedSceneValue(\.game, activeGame)
        .background(MoveMenuValidation(game: activeGame).frame(width: 0, height: 0))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Image(nsImage: Self.gameIcon)
                .resizable().scaledToFit().frame(width: 30, height: 30)
                .accessibilityLabel("Epsilon Chess")
            }
            ToolbarItem(placement: .principal) {
                if model.timeControl != nil {
                    GameClocks(model: model)
                } else {
                    // Without a principal item AppKit packs actions beside the logo.
                    Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                }
            }
            // AppKit turns a standalone Spacer into a flexible toolbar item.
            // Keep the principal clocks centered while actions follow the trailing edge.
            ToolbarItem(placement: .primaryAction) { Spacer() }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    NewGameChoices(game: activeGame)
                } label: {
                    Label("New Game", systemImage: "plus")
                }
                .help("New Game")
                .disabled(activeGame == nil)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if !model.availableClaims.isEmpty {
                    DrawClaimMenu(model: model)
                }
                Button("Take Back Move", systemImage: "arrow.uturn.backward") { model.undo() }
                .disabled(!model.canUndo).help("Take Back Move (⌘Z)")
                Button("Flip Board", systemImage: "arrow.up.arrow.down") { model.flipped.toggle() }
                .help("Flip Board")
                Button("Analyze Game…", systemImage: "waveform.path.ecg") { present(.analyze) }
                .disabled(!model.canOpenAnalysis).help("Analyze Game…")
            }
        }
        #endif
        .background(EpsilonPalette.background.ignoresSafeArea())
        .foregroundStyle(.primary)
        .sheet(isPresented: $showingAnalysis, onDismiss: { model.reviewMove(nil) }) {
            AnalysisScreen(model: model)
        }
        .confirmationDialog("Resign this game?", isPresented: $confirmingResign) {
            Button("Resign", role: .destructive) { model.resign() }
        } message: {
            Text(settings.allowTakebacks ? "You can take back a resignation with Undo." : "This ends the game.")
        }
        #if !os(macOS)
        .sheet(isPresented: $showingSettings) {
            SettingsView(settings: AppSettings.shared)
        }
        #endif
        .sheet(isPresented: $showingRepertoire) {
            OpeningRepertoireView(model: model)
                .frame(minWidth: 380, minHeight: 440)
        }
        .sheet(isPresented: $showingOpeningExplorer) {
            OpeningExplorerView(model: model)
                .frame(minWidth: 360, minHeight: 420)
        }
        #if os(macOS)
        .sheet(isPresented: $showingConsensus) { ConsensusView(position: model.position) }
        .sheet(isPresented: $showingPractice) { PracticeView() }
        .sheet(item: $editorSession) { session in
            BoardEditor(model: model, session: session)
        }
        .sheet(isPresented: $showingEngineTournament) {
            EngineTournamentView(match: model.tournament)
        }
        .sheet(isPresented: $showingEngineGallery) {
            EngineGalleryView()
        }
        #endif
        .sheet(isPresented: $showingGameLibrary) {
            GameLibraryView(model: model)
                .frame(minWidth: 420, minHeight: 420)
        }
        .sheet(isPresented: $showingEngineMatch) {
            EngineMatchView(model: model)
        }
        .sheet(isPresented: $showingFENEditor) {
            NavigationStack {
                Form {
                    TextField("FEN", text: $fenInput)
                        .font(.system(.body, design: .monospaced))
                    Text("Enter all six FEN fields. The engine validates the position and legal moves.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let fenError {
                        Text(fenError).foregroundStyle(.red)
                    }
                }
                .formStyle(.grouped)
                .navigationTitle("Load Position (FEN)")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingFENEditor = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Load") {
                            guard let start = Position(importFEN: fenInput) else {
                                fenError = "This FEN is invalid or describes a position the chess engine cannot load."
                                return
                            }
                            guard model.permitsReplacement(confirm: model.confirmReplacement) else { return }
                            model.loadPosition(start)
                            showingFENEditor = false
                        }
                    }
                }
            }
            .frame(minWidth: 420, minHeight: 220)
        }
        .fileExporter(
            isPresented: $showingFileExporter,
            document: exportDocument,
            contentType: exportFilename.hasSuffix(".pgn") ? .gamePGN : .plainText,
            defaultFilename: exportFilename
        ) { result in
            if case .failure(let error) = result {
                exportError = error.localizedDescription
            }
        }
        .fileImporter(
            isPresented: $showingPGNImporter, allowedContentTypes: [.plainText, .gamePGN],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                do {
                    try model.importPGN(
                        read: { try String(contentsOf: url, encoding: .utf8) },
                        confirm: model.confirmReplacement)
                } catch { importError = error.localizedDescription }
            case .failure(let error): importError = error.localizedDescription
            }
        }
        .alert(
            "Could Not Complete Operation",
            isPresented: Binding(
                get: { importError != nil || exportError != nil },
                set: { if !$0 { importError = nil; exportError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                importError = nil; exportError = nil
            }
        } message: {
            Text(importError ?? exportError ?? "The operation could not be completed.")
        }
    }

    private var header: some View {
        HStack {
            #if !os(macOS)
            Text("Epsilon Chess")
                .font(.title2.weight(.semibold))
            Spacer()
            #endif
            if let offer = model.epsilonOffer, model.isHumanTurn, settings.engineChoice == .epsilon {
                VStack(alignment: .leading) {
                    Text("Epsilon offers a draw").font(.headline)
                    HStack {
                        Button("Accept") { model.answerDraw(offer, accept: true) }
                        Button("Decline") { model.answerDraw(offer, accept: false) }
                    }
                }
            } else {
                turnStatus
            }
            #if !os(macOS)
            gameActions
            Button("Settings…") { showingSettings = true }
                .keyboardShortcut(",", modifiers: .command)
            #endif
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var turnStatus: some View {
        Text(model.status)
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
        .font(.system(size: model.status.hasPrefix("Your move") ? 36 : 22, weight: settings.usesInk ? .black : .bold))
            #else
        .font(.headline.weight(.semibold))
            #endif
            .foregroundStyle(model.isReviewing && !settings.usesInk ? Color.orange : Color.primary)
            .lineLimit(2)
            .minimumScaleFactor(0.75)
            .accessibilityLabel("Game status")
            .accessibilityValue(model.status)
            .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder private var gameActions: some View {
        #if os(macOS)
        if model.canUndoAndResetClock {
            Button("Undo & Reset Clock") { model.undoAndResetClock() }
                .fixedSize()
                .help("Take back the turn and reset your clock to this game’s starting time.")
        }
        #endif
        if model.isReviewing {
            Button(model.isBetweenMatchGames ? "Final Position" : "Resume Live Game") { model.reviewMove(nil) }
                .playControls(prominent: true)
                .controlSize(.small)
        }
        if model.isBetweenMatchGames {
            HStack {
                Button("Next Game") { model.advanceEngineMatch() }.buttonStyle(.borderedProminent)
                Button("Stop Match") { model.requestMatchStop(confirmDiscard: confirmDiscardMatch) }
            }
            .controlSize(.small)
        } else if model.isEngineMatchRunning {
            Button("Stop Match") { model.requestMatchStop(confirmDiscard: confirmDiscardMatch) }
        }
    }

    #if os(macOS)
    private var historyPanel: some View {
        MoveList(model: model, playSidebar: true).background { panelBackground }
    }

    private func stackedPanels(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            historyPanel.frame(height: (height * 0.62).rounded(.down))
            Divider()
            reasoningPanel
        }
        .frame(height: height)
    }

    private var reasoningPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                GMPanel(model: model).padding(.horizontal, 8)
                Text("Engine Reasoning")
                    .playHeading(PlayInk.mint)
                    .accessibilityAddTraits(.isHeader)
                    .padding(8)
                if model.permitsCommentary, !model.commentary.caption.isEmpty {
                    Text(model.commentary.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                    Divider()
                }
                EngineDetails(model: model, standalone: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.visible)
        .background { panelBackground }
    }

    private func capturedStrip(_ captures: CaptureSummary) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(PieceColor.allCases, id: \.self) { side in
                let pieces = captures.pieces(for: side)
                let player =
                    model.isEngineMatchRunning
                    ? (side == .white ? model.engineMatchWhiteName : model.engineMatchBlackName)
                    : (model.isLocalTwoPlayer ? "" : (model.humanColor == side ? "You" : "Computer"))
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        Text(
                            [player, side.name, "Captured \(pieces.count)"].filter { !$0.isEmpty }.joined(
                                separator: " · ")
                        )
                        .lineLimit(1).minimumScaleFactor(0.7)
                        if let lead = captures.lead(for: side) {
                            Text("(+\(lead))").bold().monospacedDigit().fixedSize()
                                .accessibilityLabel("Ahead by \(lead) in captured material")
                        }
                    }
                    .font(.system(size: 15, weight: .semibold))
                    CapturedPieces(pieces: pieces, side: side)
                }
                .frame(minWidth: 0, maxWidth: .infinity)
            }
        }
    }
    #endif

    private var playerStrip: some View {
        HStack {
            if model.isEngineMatchRunning {
                Label("\(model.engineMatchWhiteName) · White", systemImage: "cpu")
                Spacer()
                Text("vs").foregroundStyle(.secondary)
                Spacer()
                Label("\(model.engineMatchBlackName) · Black", systemImage: "cpu")
            } else {
                Label(
                    model.isLocalTwoPlayer ? "White" : (model.whiteAtBottom ? "You · White" : "Epsilon · White"),
                    systemImage: "person")
                Spacer()
                Text("vs").foregroundStyle(.secondary)
                Spacer()
                Label(
                    model.isLocalTwoPlayer ? "Black" : (model.whiteAtBottom ? "Epsilon · Black" : "You · Black"),
                    systemImage: model.isLocalTwoPlayer ? "person" : "cpu")
            }
        }
        .font(.subheadline)
    }

    private var openingLineBanner: some View {
        HStack(spacing: 8) {
            Text("Opening:")
                .foregroundStyle(.secondary)
            if let opening = model.record.opening {
                Text(opening.name)
                Text("· \(opening.eco)")
                    .foregroundStyle(.secondary)
            } else {
                Text(model.record.sanMoves.isEmpty ? "Awaiting first moves" : "Unclassified")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.system(size: 15))
    }

    #if os(macOS)
    private var presentingDialog: Bool {
        showingConsensus || showingPractice || editorSession != nil || showingAnalysis || confirmingResign
            || showingPGNImporter || showingFENEditor || showingRepertoire || showingOpeningExplorer
            || showingGameLibrary || showingEngineMatch || showingEngineTournament || showingEngineGallery
            || showingFileExporter || importError != nil || exportError != nil
    }

    private var gameContext: GameContext? {
        dialogs.context(for: model, sheetOpen: presentingDialog, present: present)
    }

    private var activeGame: GameContext? {
        model.promotionChoices == nil ? gameContext : nil
    }

    private func present(_ action: GameAction) {
        guard activeGame != nil else { return }
        switch action {
        case .newGame(let choice):
            choice.start(on: model, confirm: model.confirmReplacement)
        case .consensus:
            guard model.canCompareEngines else { return }
            showingConsensus = true
        case .practice:
            guard model.canPractice else { return }
            showingPractice = true
        case .editBoard:
            editorSession = model.editorSession
        case .match: showingEngineMatch = true
        case .tournament: showingEngineTournament = true
        case .gallery: showingEngineGallery = true
        case .library: showingGameLibrary = true
        case .importPGN: showingPGNImporter = true
        case .loadFEN:
            fenInput = model.position.fen
            fenError = nil
            showingFENEditor = true
        case .savePGN: prepareExport(model.annotatedPGN, filename: "epsilon-chess-game.pgn")
        case .saveFEN: prepareExport(model.position.fen, filename: "epsilon-chess-position.fen")
        case .pastePGN:
            do {
                try model.importPGN(
                    read: { NSPasteboard.general.string(forType: .string) },
                    confirm: model.confirmReplacement)
            } catch { importError = error.localizedDescription }
        case .copyPGN: copyToClipboard(model.annotatedPGN)
        case .copyFEN: copyToClipboard(model.position.fen)
        case .replayLink, .positionLink:
            let replay = action == .replayLink
            if let link = Self.shareLink(
                content: replay ? model.annotatedPGN : model.position.fen,
                key: replay ? "pgn" : "fen")
            {
                copyToClipboard(link)
            } else {
                exportError = "Could not create the share link."
            }
        case .analyze:
            guard model.canOpenAnalysis else { return }
            showingAnalysis = true
            if model.moveAnalysis.isEmpty && !model.isAnalyzing { model.startAnalysis() }
        case .explore:
            model.beginOpeningExplorer()
            showingOpeningExplorer = true
        case .repertoire: showingRepertoire = true
        case .resign:
            if settings.confirmResign { confirmingResign = true } else { model.resign() }
        }
    }

    @ViewBuilder private var movePrompt: some View {
        if let move = model.pendingMove {
            VStack(spacing: 3) {
                Text("Confirm \(Sq.name(move.from)) → \(Sq.name(move.to))")
                HStack {
                    Button("Cancel") { model.cancelPendingMove() }
                    Button("Play") { model.confirmPendingMove() }.buttonStyle(.borderedProminent)
                }
            }
        } else if let move = model.premove {
            VStack(spacing: 3) {
                Text("Premove \(model.premoves.count)/5  \(Sq.name(move.from)) → \(Sq.name(move.to))")
                Button("Cancel Premove") { model.cancelPremove() }
            }
        }
    }
    #else
    private var boardToolbar: some View {
        toolbarControls
            .padding(.horizontal, 2)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var toolbarControls: some View {
        BoardToolbarLayout(spacing: 8) {
            Menu {
                Button("Play as White") { model.newGame(as: .white) }
                Button("Play as Black") { model.newGame(as: .black) }
                Button("Local Two-Player Game") { model.newLocalGame() }
                Button("Computer vs Computer…") { showingEngineMatch = true }
                Button("Import PGN…") { showingPGNImporter = true }
                Button("Load FEN Position…") {
                    fenInput = model.position.fen; fenError = nil; showingFENEditor = true
                }
                Button("Game Library…") { showingGameLibrary = true }
                #if os(macOS)
                Button("Board Editor…") { present(.editBoard) }
                    .disabled(model.editorSession == nil)
                Button("Engine Tournament…") { showingEngineTournament = true }
                Button("Engine Gallery…") { showingEngineGallery = true }
                #endif
                Divider()
                TimeControlPicker(model: model)
            } label: {
                toolbarButton("plus", title: "NEW GAME", prominent: true)
            }
            Button {
                showingEngineMatch = true
            } label: {
                toolbarButton("cpu", title: "COMPUTER VS COMPUTER")
            }
            Button {
                model.beginOpeningExplorer(); showingOpeningExplorer = true
            } label: {
                toolbarButton("book.closed", title: "OPENING EXPLORER")
            }
            Button {
                showingRepertoire = true
            } label: {
                toolbarButton("books.vertical", title: "REPERTOIRE")
            }
            Menu {
                Button("Copy to Clipboard", systemImage: "doc.on.doc") {
                    copyToClipboard(model.annotatedPGN)
                }
                Button("Save as File…", systemImage: "square.and.arrow.down") {
                    prepareExport(model.annotatedPGN, filename: "epsilon-chess-game.pgn")
                }
            } label: {
                toolbarButton("square.and.arrow.up", title: "EXPORT PGN")
            }
            Menu {
                Button("Copy to Clipboard", systemImage: "doc.on.doc") {
                    copyToClipboard(model.position.fen)
                }
                Button("Save as File…", systemImage: "square.and.arrow.down") {
                    prepareExport(model.position.fen, filename: "epsilon-chess-position.fen")
                }
            } label: {
                toolbarButton("doc.text", title: "EXPORT FEN")
            }
            Menu {
                Button("Copy Read-only Replay Link", systemImage: "link") {
                    if let link = Self.shareLink(content: model.annotatedPGN, key: "pgn") {
                        copyToClipboard(link)
                    } else {
                        exportError = "Could not create the replay link."
                    }
                }
                Button("Copy Position Link", systemImage: "link") {
                    if let link = Self.shareLink(content: model.position.fen, key: "fen") {
                        copyToClipboard(link)
                    } else {
                        exportError = "Could not create the position link."
                    }
                }
            } label: {
                toolbarButton("link", title: "SHARE")
            }
            Button {
                model.undo()
            } label: {
                toolbarButton("arrow.uturn.backward", title: "TAKE BACK")
            }
            .disabled(!model.canUndo)
            Button {
                showingAnalysis = true
                if model.moveAnalysis.isEmpty && !model.isAnalyzing { model.startAnalysis() }
            } label: {
                toolbarButton("waveform.path.ecg", title: "ANALYZE")
            }
            .disabled(
                model.isEngineMatchRunning || model.record.moves.isEmpty || model.isThinking || model.isConsideringDraw
            )
            .help("Open the dedicated game analysis screen")
            Button {
                model.requestHint()
            } label: {
                toolbarButton("lightbulb", title: "HINT")
            }
            .disabled(!model.isHumanTurn)
            Button {
                model.flipped.toggle()
            } label: {
                toolbarButton("arrow.up.arrow.down", title: "FLIP")
            }
            Button {
                model.offerDraw()
            } label: {
                toolbarButton("equal.circle", title: "OFFER DRAW")
            }
            .disabled(!model.canOfferDraw)
            Button {
                if settings.confirmResign { confirmingResign = true } else { model.resign() }
            } label: {
                toolbarButton("flag", title: "RESIGN")
            }
            .disabled(!model.canResign)
            if let move = model.pendingMove {
                HStack(spacing: 6) {
                    Text("Confirm \(Sq.name(move.from)) → \(Sq.name(move.to))").font(
                        .system(size: 11, weight: .semibold))
                    Button("Play") { model.confirmPendingMove() }.font(.system(size: 13, weight: .semibold))
                    Button("Cancel") { model.cancelPendingMove() }.font(.system(size: 13, weight: .regular))
                }.padding(.horizontal, 10).padding(.vertical, 7).background(
                    EpsilonPalette.amber.opacity(0.13), in: Capsule())
            } else if let move = model.premove {
                HStack(spacing: 6) {
                    Text("PREMOVE \(model.premoves.count)/5  \(Sq.name(move.from)) → \(Sq.name(move.to))").font(
                        .system(size: 13, weight: .semibold)
                    ).foregroundStyle(EpsilonPalette.amber)
                    Button("×") { model.cancelPremove() }.font(.system(size: 13, weight: .semibold))
                }
            }
            Menu {
                Picker("Board perspective", selection: $settings.boardPerspective) {
                    ForEach(BoardPerspective.allCases) { mode in
                        Text(mode.name).tag(mode)
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "cube.transparent")
                    Text(settings.boardPerspective.name.uppercased())
                        .font(.system(size: 11, weight: .semibold)).tracking(0.3)
                }
                .foregroundStyle(EpsilonPalette.amber)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(EpsilonPalette.amber.opacity(0.10), in: Capsule())
            }
        }
    }

    #endif

    static func shareLink(content: String, key: String) -> String? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "play.epsilonchess.org"
        components.path = "/share"

        var fragment = URLComponents()
        fragment.queryItems = [URLQueryItem(name: key, value: content)]
        components.percentEncodedFragment = fragment.percentEncodedQuery
        return components.url?.absoluteString
    }

    private func prepareExport(_ text: String, filename: String) {
        exportDocument = TextExportDocument(text: text)
        exportFilename = filename
        showingFileExporter = true
    }

    private func copyToClipboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    #if !os(macOS)
    private func toolbarButton(_ icon: String, title: String, prominent: Bool = false) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
            Text(title).font(.system(size: 11, weight: .semibold)).tracking(0.3)
        }
        .foregroundStyle(prominent ? Color.primary : Color.primary.opacity(0.82))
        .padding(.horizontal, 11).padding(.vertical, 10)
        .background(prominent ? EpsilonPalette.amber : EpsilonPalette.elevated, in: Capsule())
    }
    #endif
}

#if !os(macOS)
/// Wrap complete controls at the available pane width, keeping native menus and
/// buttons at their intrinsic sizes instead of compressing their labels.
private struct BoardToolbarLayout: Layout {
    let spacing: CGFloat

    private struct Item {
        let index: Int
        let size: CGSize
        let origin: CGPoint
    }

    private func arrange(_ subviews: Subviews, width: CGFloat?) -> (items: [Item], size: CGSize) {
        let limit = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? .infinity
        var items: [Item] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for index in subviews.indices {
            let ideal = subviews[index].sizeThatFits(.unspecified)
            let size =
                ideal.width > limit
                ? subviews[index].sizeThatFits(ProposedViewSize(width: limit, height: nil))
                : ideal
            if x > 0 && x + size.width > limit {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            items.append(Item(index: index, size: size, origin: CGPoint(x: x, y: y)))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (items, CGSize(width: usedWidth, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, width: bounds.width)
        for item in layout.items {
            subviews[item.index].place(
                at: CGPoint(x: bounds.minX + item.origin.x, y: bounds.minY + item.origin.y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
            )
        }
    }
}

#endif

#if os(macOS)
struct CaptureSummary {
    private let white: [Piece]
    private let black: [Piece]
    private let difference: Int

    init(record: GameRecord, ply: Int) {
        white = record.captured(by: .white, through: ply)
        black = record.captured(by: .black, through: ply)
        let whiteValue = white.reduce(0) { $0 + $1.kind.value }
        let blackValue = black.reduce(0) { $0 + $1.kind.value }
        difference = (whiteValue - blackValue) / 100
    }

    var isEmpty: Bool { white.isEmpty && black.isEmpty }
    func pieces(for side: PieceColor) -> [Piece] { side == .white ? white : black }

    func lead(for side: PieceColor) -> Int? {
        let points = side == .white ? difference : -difference
        return points > 0 ? points : nil
    }
}

#endif

private struct GameClocks: View {
    let model: GameModel

    private func clockTitle(_ color: PieceColor) -> String {
        if model.isEngineMatchRunning {
            return color == .white ? model.engineMatchWhiteName : model.engineMatchBlackName
        }
        if model.isLocalTwoPlayer { return color == .white ? "White" : "Black" }
        return color == model.humanColor ? "You" : "Epsilon"
    }

    var body: some View {
        if let control = model.timeControl {
            let top: PieceColor = model.whiteAtBottom ? .black : .white
            let summary = "\(control.category) · \(control.label)"
            #if os(macOS)
            HStack(spacing: 6) {
                ClockView(model: model, color: top, title: clockTitle(top))
                Text(control.label)
                    .font(.caption.monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.75).frame(width: 60)
                    .accessibilityLabel(summary)
                ClockView(model: model, color: top.opposite, title: clockTitle(top.opposite))
            }
            .fixedSize()
            .help(summary)
            #else
            VStack(spacing: 6) {
                ClockView(model: model, color: top, title: clockTitle(top))
                ClockView(model: model, color: top.opposite, title: clockTitle(top.opposite))
                Text(summary).font(.system(size: 14)).foregroundStyle(.secondary)
            }
            #endif
        }
    }
}

private struct EngineDetails: View {
    let model: GameModel
    var standalone = false

    var body: some View {
        let side = model.reasoningSide
        let reasoning = Reasoning(side: side)
        let ply = model.reviewPly ?? model.record.moves.count
        if AppSettings.shared.showExplanations || model.hint != nil {
            VStack(alignment: .leading, spacing: 4) {
                if ply > 0 {
                    Text("\(model.position.sideToMove.opposite.name) played \(model.record.sanMoves[ply - 1])")
                        .font(.headline)
                }
                if ply == model.record.moves.count, let result = model.result {
                    Text(result.description)
                } else {
                    Text("\(model.isReviewing ? "History" : "Board") · \(model.position.sideToMove.name) to move")
                }
                if let reading = model.displayedReading {
                    Text(reasoning.outlook(reading))
                    Text(reasoning.scores(reading)).monospacedDigit()
                    Text("Static, before draw scaling and tempo. Positive favors \(side.name).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
        } else if standalone {
            Text("Enable “Explain the computer’s moves” in Settings → Game to see move analysis.")
                .foregroundStyle(.secondary)
                .padding(8)
        }
        if let hint = model.hint, !model.isReviewing {
            DecisionView(
                title: "Hint · \(model.position.sideToMove.name) \(hint.san)", decision: hint,
                mover: model.position.sideToMove, reasoning: reasoning)
        }
        if let choice = model.lastChoice, AppSettings.shared.showExplanations {
            DecisionView(
                title: "\(choice.mover.name)’s decision · \(choice.decision.san)",
                decision: choice.decision, mover: choice.mover, reasoning: reasoning, choice: choice)
        }
    }
}

struct SidePanel: View {
    let model: GameModel

    var body: some View {
        VStack(spacing: 8) {
            GameClocks(model: model)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    MoveList(model: model)
                    EngineDetails(model: model)
                }
            }
        }
        .padding(8)
        .frame(maxHeight: .infinity)
    }
}

/// A dedicated review surface. The board is read-only here; history navigation
/// changes the displayed position, not the live game or its clock.
struct AnalysisScreen: View {
    #if os(macOS)
    private let paneGap: CGFloat = 12
    private let stackedGap: CGFloat = 10
    #else
    private let paneGap: CGFloat = 10
    private let stackedGap: CGFloat = 8
    #endif
    let model: GameModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Game Analysis").font(.title2.weight(.semibold))
                Spacer()
                Button("Resume Live Game") {
                    model.reviewMove(nil)
                    dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(8)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: paneGap) {
                    reviewBoard.frame(minWidth: 320, idealWidth: 540, maxWidth: .infinity)
                    ScrollView { analysisDetails }.frame(minWidth: 300, idealWidth: 360, maxWidth: 450)
                }
                ScrollView {
                    VStack(spacing: stackedGap) {
                        reviewBoard
                        analysisDetails
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        #if os(macOS)
        .frame(minWidth: 760, idealWidth: 1050, minHeight: 560, idealHeight: 740)
        #endif
    }

    private var reviewBoard: some View {
        VStack(spacing: 6) {
            Text(model.status).font(.headline)
            BoardView(model: model, showsAnnotationControls: false)
                #if !os(macOS)
            .allowsHitTesting(false)
            .focusable(false)
            .accessibilityHidden(true)
                #endif
        }
    }

    private var analysisDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            MoveList(model: model)
            #if os(macOS)
            GMPanel(model: model)
            #endif
            if AppSettings.shared.showExplanations {
                PositionExplanationView(explanation: model.displayedPositionExplanation)
            }
            GameAnalysisPanel(model: model)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PositionExplanationView: View {
    let explanation: String?

    var body: some View {
        if let explanation {
            VStack(alignment: .leading, spacing: 4) {
                Text("Position").font(.headline)
                Text(explanation).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
                Text(
                    "Static estimates in centipawns. + favors White, − favors Black. Before draw scaling and the side-to-move bonus."
                )
                .font(.system(size: 14)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
        }
    }
}

struct DecisionView: View {
    let title: String
    let decision: Decision
    let mover: PieceColor
    let reasoning: Reasoning
    var choice: RecordedChoice? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold))
            VStack(alignment: .leading, spacing: 5) {
                Text(choice?.sourceLabel ?? decision.source.label)
                    .font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(EpsilonPalette.amber.opacity(0.16), in: Capsule())
                    .foregroundStyle(EpsilonPalette.amber)
                Text(reasoning.trace(decision.summary, mover: mover)).font(.system(size: 14))
            }
            if let choice {
                Text(choice.explanation(for: reasoning.side)).font(.system(size: 15)).fixedSize(
                    horizontal: false, vertical: true)
                DisclosureGroup("Move comparison · \(decision.san)") {
                    VStack(alignment: .leading, spacing: 6) {
                        if let before = choice.before.reading {
                            Text("Before · " + reasoning.scores(before))
                        }
                        if let after = choice.after.reading {
                            Text("After · " + reasoning.scores(after))
                        }
                        Text("Static · positive favors \(reasoning.side.name)").foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !decision.line.isEmpty {
                Text((choice == nil ? "Hint line · " : "Expected line · ") + decision.line).font(
                    .system(size: 13, design: .monospaced)
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            if let score = reasoning.search(decision.evaluation, mover: mover),
                choice == nil || decision.notes.isEmpty || decision.source == .neural
            {
                Text("Search for \(reasoning.side.name) · \(score)").monospacedDigit()
            }
            if decision.evaluation != nil || decision.variations.contains(where: { $0.evaluation != nil }) {
                Text("Numeric scores in pawns · positive favors \(reasoning.side.name).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if decision.variations.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Text(choice == nil ? "Hint lines" : "Recorded alternatives").font(
                        .system(size: 15, weight: .semibold)
                    ).foregroundStyle(EpsilonPalette.muted)
                    ForEach(decision.variations) { variation in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text("\(variation.rank)").font(.system(size: 14, design: .monospaced).bold())
                                .foregroundStyle(EpsilonPalette.amber).frame(width: 12, alignment: .leading)
                            Text(variation.line).font(.system(size: 14, design: .monospaced))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 2)
                            if let score = reasoning.search(variation.evaluation, mover: mover) {
                                Text(score).font(.system(size: 14, design: .monospaced)).foregroundStyle(
                                    EpsilonPalette.muted)
                            }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(decision.notes) { note in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(note.step.rawValue)")
                            .font(.system(size: 14, design: .monospaced).bold())
                            .frame(width: 19, height: 19)
                            .background(
                                note.decisive ? EpsilonPalette.amber : Color.primary.opacity(0.10), in: Circle()
                            )
                            .foregroundStyle(note.decisive ? Color.white : Color.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.step.title).font(.system(size: 15, weight: .semibold))
                            Text(reasoning.trace(note.text, mover: mover)).font(.system(size: 15)).foregroundStyle(
                                EpsilonPalette.muted
                            )
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(8)
    }
}

private struct TimeoutBanner: View {
    let model: GameModel

    @ViewBuilder var body: some View {
        if let timeoutMessage = model.timeoutMessage {
            Label(timeoutMessage, systemImage: "flag.fill")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

struct MoveList: View {
    let model: GameModel
    var playSidebar = false
    @State private var legendExpanded = false
    private var sanMoves: [String] { model.record.sanMoves }
    private var currentPly: Int { model.reviewPly ?? sanMoves.count }

    #if os(macOS)
    @FocusState private var historyFocused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    @MainActor
    static func step(_ key: KeyEquivalent, modifiers: EventModifiers, voiceOver: Bool, model: GameModel) -> Bool {
        // Arrow events can carry the numeric pad flag even on a laptop keyboard.
        guard !voiceOver, modifiers.subtracting(.numericPad).isEmpty,
            model.canOpenAnalysis
        else { return false }
        let count = model.record.moves.count
        let ply = model.reviewPly ?? count
        switch key {
        case .leftArrow where ply > 0: model.reviewMove(ply - 1)
        case .rightArrow where ply < count: model.reviewMove(ply + 1)
        default: return false
        }
        return true
    }
    #endif

    private func onSelect(_ ply: Int) {
        guard model.promotionChoices == nil else { return }
        #if os(macOS)
        if !voiceOver { historyFocused = true }
        #endif
        model.reviewMove(ply)
    }

    private var layout: HistoryRows {
        HistoryRows(count: sanMoves.count, blackStarts: model.record.start.sideToMove == .black)
    }

    private func turn(_ index: Int) -> some View {
        HStack(spacing: 1) {
            Text("\(model.record.start.fullmoveNumber + index).")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            ForEach([PieceColor.white, .black], id: \.self) { side in
                if let ply = layout.ply(turn: index, side: side) {
                    moveButton(ply, side: side, number: model.record.start.fullmoveNumber + index)
                } else {
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func moveButton(_ ply: Int, side: PieceColor, number: Int) -> some View {
        let quality = model.qualities[ply]
        let san = sanMoves[ply - 1]
        let highlighted = AppSettings.shared.usesInk && currentPly == ply
        return Button {
            onSelect(ply)
        } label: {
            VStack(spacing: 1) {
                Text(san).font(.system(size: 13, weight: highlighted ? .bold : .medium))
                    .foregroundStyle(highlighted ? PlayInk.black : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.72)
                if let quality { QualityBadge(label: quality.label, diameter: 17) }
            }
            .frame(maxWidth: .infinity)
            .frame(height: HistoryRows.height)
            .background {
                if highlighted {
                    Color.clear.inkCard(PlayInk.lemon, depth: 0)
                } else {
                    RoundedRectangle(cornerRadius: 5).fill(.primary.opacity(currentPly == ply ? 0.11 : 0))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(currentPly == ply ? .isSelected : [])
        .help(quality?.explanation ?? san)
        .accessibilityLabel(HistoryRows.spokenMove(number: number, side: side, san: san, quality: quality))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Move History").playHeading(PlayInk.lemon)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(sanMoves.count) \(sanMoves.count == 1 ? "move" : "moves")")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .help(HistoryRows.plyDefinition)
                    .accessibilityHint(HistoryRows.plyDefinition)
            }
            #if os(macOS)
            .contentShape(Rectangle())
            .onTapGesture {
                if !voiceOver && model.promotionChoices == nil { historyFocused = true }
            }
            .help("Click Move History or a move, then use ← and → to step through the game.")
            #endif
            MoveLegendView(isExpanded: $legendExpanded)
            HStack(spacing: AppSettings.shared.usesInk ? 5 : 8) {
                Button {
                    onSelect(0)
                } label: {
                    Image(systemName: "backward.end.fill")
                }.help("Starting position").accessibilityLabel("Starting position").disabled(currentPly == 0)
                Button {
                    onSelect(max(0, currentPly - 1))
                } label: {
                    Image(systemName: "chevron.left")
                }.help("Previous move").accessibilityLabel("Previous move").disabled(currentPly == 0)
                Button {
                    onSelect(min(sanMoves.count, currentPly + 1))
                } label: {
                    Image(systemName: "chevron.right")
                }.help("Next move").accessibilityLabel("Next move").disabled(currentPly >= sanMoves.count)
                Button {
                    onSelect(sanMoves.count)
                } label: {
                    Image(systemName: "forward.end.fill")
                }.help("Latest position").accessibilityLabel("Latest position").disabled(currentPly >= sanMoves.count)
                Spacer(minLength: 0)
                if model.isReviewing {
                    Text("Review").font(.caption.weight(.semibold))
                        .foregroundStyle(AppSettings.shared.usesInk ? Color.primary : Color.orange)
                        .fixedSize()
                }
            }
            .controlSize(.regular)
            .playControls()
        }
    }

    private func column(_ turns: Range<Int>) -> some View {
        LazyVStack(spacing: HistoryRows.spacing) {
            ForEach(turns, id: \.self) { index in
                turn(index).id(index)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func moves(in size: CGSize, proxy: ScrollViewProxy) -> some View {
        if sanMoves.isEmpty {
            Text("No moves yet.").font(.system(size: 14)).foregroundStyle(EpsilonPalette.muted).padding(.vertical, 10)
        } else {
            let columns = layout.columns(in: size)
            let selected = layout.turn(for: currentPly)
            HStack(alignment: .top, spacing: 7) {
                column(columns[0]).accessibilitySortPriority(1)
                if columns.count == 2 { column(columns[1]) }
            }
            .overlay { if columns.count == 2 { HistoryColumnRule() } }
            .modifier(
                HistoryScrollSelection(
                    ply: currentPly, size: size, columns: columns,
                    legendExpanded: legendExpanded
                ) {
                    proxy.scrollTo(selected)
                })
        }
    }

    private func standaloneHistory(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            controls
            if sanMoves.isEmpty {
                moves(in: .zero, proxy: proxy)
            } else {
                GeometryReader { viewport in
                    ScrollView { moves(in: viewport.size, proxy: proxy) }
                        .scrollIndicators(.visible)
                }
                .frame(height: min(200, CGFloat(layout.turns) * (HistoryRows.height + HistoryRows.spacing)))
            }
        }
        .padding(8)
    }

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                #if os(macOS)
                if playSidebar {
                    HistoryViewport {
                        VStack(alignment: .leading, spacing: 4) {
                            TimeoutBanner(model: model)
                            OpeningHeading(model: model)
                            Divider()
                            controls.padding(8)
                        }
                    } moves: { size in
                        moves(in: CGSize(width: size.width - 16, height: size.height), proxy: proxy)
                            .padding(.horizontal, 8)
                    }
                } else {
                    standaloneHistory(proxy: proxy)
                }
                #else
                standaloneHistory(proxy: proxy)
                #endif
            }
        }
        #if os(macOS)
        .focusable(!voiceOver && !sanMoves.isEmpty && model.promotionChoices == nil)
        .focusEffectDisabled()
        .focused($historyFocused)
            #if DEBUG
        .onAppear { if HistoryCapture.enabled { historyFocused = true } }
            #endif
        .overlay(alignment: .leading) {
            if historyFocused { Capsule().fill(.secondary).frame(width: 2).padding(.vertical, 8) }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard historyFocused else { return .ignored }
            return Self.step(press.key, modifiers: press.modifiers, voiceOver: voiceOver, model: model)
                ? .handled : .ignored
        }
        // Keep both pointer clicks and button keyboard shortcuts out of the picker.
        .disabled(model.promotionChoices != nil)
        .allowsHitTesting(model.promotionChoices == nil)
        #endif
    }
}

struct TimeControlPicker: View {
    @Bindable var model: GameModel
    var body: some View {
        Picker("Time Control (next game)", selection: $model.preferredTimeControl) {
            Text("Untimed").tag(TimeControl?.none)
            ForEach(TimeControl.presets, id: \.self) { tc in
                Text("\(tc.category) \(tc.label)").tag(TimeControl?.some(tc))
            }
        }
    }
}

struct ClockView: View {
    let model: GameModel
    let color: PieceColor
    let title: String
    var body: some View {
        let left = model.timeLeft(color) ?? 0
        let running = model.clockRunning(color)
        #if os(macOS)
        TournamentFace(
            color: color, title: title, seconds: left, running: running,
            expired: model.flaggedColor == color && model.timeoutMessage != nil)
        #else
        HStack(spacing: 8) {
            Circle().fill(color == .white ? Color.white : Color.black)
                .overlay(Circle().stroke(Color.primary.opacity(0.22), lineWidth: 1)).frame(width: 8, height: 8)
            Text(title).font(.body).lineLimit(1)
            Spacer()
            if model.flaggedColor == color && model.timeoutMessage != nil {
                Label("Out of time", systemImage: "flag.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.red)
            }
            Text(Self.format(left))
                .font(.system(size: 18, weight: .semibold, design: .monospaced))
                .foregroundStyle(model.flaggedColor == color || (left < 10 && running) ? Color.red : Color.primary)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(
            running ? EpsilonPalette.amber.opacity(0.13) : EpsilonPalette.elevated,
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(alignment: .leading) {
            if running { Capsule().fill(EpsilonPalette.amber).frame(width: 3).padding(.vertical, 7) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) clock, \(Self.format(left))")
        #endif
    }

    static func format(_ seconds: Double) -> String {
        let s = max(0, seconds)
        if s < 10 { return String(format: "0:%04.1f", s) }
        let whole = Int(s.rounded(.down))
        return whole >= 3600
            ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

struct GameLibraryView: View {
    @Bindable var model: GameModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    #if os(macOS)
    private func restoreLibrary() {
        let panel = NSOpenPanel()
        panel.prompt = "Restore Library"
        panel.message =
            "Choose a library backup. Its games are added to the games on this Mac. Games you deleted return if the backup contains them. Relaunch after restoring."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.storage.restoreLibrary(from: url)
            dismiss()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func backupLibrary() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Epsilon-library-\(UUID().uuidString).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.storage.export(.currentLibrary, to: url)
            guard model.storage.canSave() else { return }
            let alert = NSAlert()
            alert.messageText = "Library backup verified"
            alert.informativeText =
                "Rollback restores the pre-migration library (empty for new installations). Later changes remain only in the backup. Relaunch after rollback."
            alert.addButton(withTitle: "Keep current library")
            alert.addButton(withTitle: "Roll back").hasDestructiveAction = true
            if alert.runModal() == .alertSecondButtonReturn {
                try model.storage.rollbackLibrary(afterExportTo: url)
                dismiss()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
    #endif

    private var visibleGames: [ArchivedGame] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.archivedGames }
        return model.archivedGames.filter {
            $0.result.localizedCaseInsensitiveContains(query)
                || ($0.timeControl?.localizedCaseInsensitiveContains(query) ?? false)
                || $0.pgn.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let error = model.storageError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.red)
                }
                if model.storage.isLibraryUnavailable {
                    Text("Library quarantined. Close this window to export the original data.")
                } else if model.archivedGames.isEmpty {
                    ContentUnavailableView(
                        "No completed games yet",
                        systemImage: "books.vertical",
                        description: Text(
                            "Completed games are saved here automatically. Active games are restored when you relaunch Epsilon Chess."
                        )
                    )
                } else if visibleGames.isEmpty {
                    ContentUnavailableView("No matching games", systemImage: "magnifyingglass")
                } else {
                    ForEach(visibleGames) { game in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(game.result)
                                .font(.headline)
                            HStack(spacing: 8) {
                                Text(game.playedAt.formatted(date: .abbreviated, time: .shortened))
                                if let control = game.timeControl {
                                    Text("· \(control)")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            HStack {
                                Button("Review Game") {
                                    guard model.permitsReplacement(confirm: model.confirmReplacement) else { return }
                                    model.loadArchivedGame(game)
                                    if model.storageError == nil { dismiss() }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!model.canImportGame)
                                ShareLink(item: game.pgn) {
                                    Label("Share PGN", systemImage: "square.and.arrow.up")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .padding(.vertical, 4)
                        .swipeActions {
                            Button(role: .destructive) {
                                model.deleteArchivedGame(id: game.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Game Library")
            #if os(macOS)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if model.storage.contains(.currentLibrary) {
                        Button("Back Up Library…") { backupLibrary() }
                    }
                    Button("Restore Library…") { restoreLibrary() }
                    .disabled(!model.storage.acceptsRestore)
                }
            }
            #endif
            .searchable(text: $searchText, prompt: "Search games")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }
}

struct SavedAnalysisVariation: Codable, Identifiable {
    @MainActor
    func promote(on model: GameModel, confirm: () -> Bool) -> Bool {
        #if os(macOS)
        guard model.permitsReplacement(confirm: confirm) else { return false }
        #endif
        return model.loadExplorerVariation(
            startFEN: gameStartFEN, prefixMoves: prefixMoves,
            continuationMoves: continuationMoves)
            && model.promoteExplorerVariation()
    }

    let id: UUID
    var name: String
    var parentID: UUID? = nil
    let gameStartFEN: String
    let prefixMoves: [String]
    let continuationMoves: [String]
    let savedAt: Date
}

/// Offline variation explorer. Saved branches never change the active game until promoted.
struct OpeningExplorerView: View {
    @Bindable var model: GameModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("analysisVariations.v1") private var storedVariations = "[]"
    @State private var variationName = ""
    @State private var activeParentID: UUID?

    private var variations: [SavedAnalysisVariation] {
        guard let data = storedVariations.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([SavedAnalysisVariation].self, from: data)
        else { return [] }
        return decoded.sorted { $0.savedAt > $1.savedAt }
    }

    private var hierarchicalVariations: [SavedAnalysisVariation] {
        let items = variations
        var ordered: [SavedAnalysisVariation] = []
        var visited = Set<UUID>()
        func append(_ item: SavedAnalysisVariation) {
            guard visited.insert(item.id).inserted else { return }
            ordered.append(item)
            for child in items.filter({ $0.parentID == item.id }) {
                append(child)
            }
        }
        for root in items where root.parentID == nil { append(root) }
        // Keep any orphaned legacy/corrupt entries visible rather than hiding them.
        for item in items { append(item) }
        return ordered
    }

    private func persist(_ updated: [SavedAnalysisVariation]) {
        guard let data = try? JSONEncoder().encode(updated),
            let encoded = String(data: data, encoding: .utf8)
        else { return }
        storedVariations = encoded
    }

    private func saveVariation() {
        let name = variationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let continuation = model.explorerContinuationUCI
        guard !name.isEmpty, !continuation.isEmpty else { return }
        var updated = variations
        updated.append(
            SavedAnalysisVariation(
                id: UUID(),
                name: name,
                parentID: activeParentID,
                gameStartFEN: model.explorerVariationStartFEN,
                prefixMoves: model.explorerVariationPrefixMoves,
                continuationMoves: continuation,
                savedAt: Date()
            ))
        persist(updated)
        variationName = ""
    }

    private func descendantIDs(of parentID: UUID, in items: [SavedAnalysisVariation]) -> Set<UUID> {
        var result = Set<UUID>()
        var frontier = [parentID]
        while let current = frontier.popLast() {
            let children = items.filter { $0.parentID == current }.map(\.id)
            for child in children where result.insert(child).inserted { frontier.append(child) }
        }
        return result
    }

    private func variationDepth(_ variation: SavedAnalysisVariation, in items: [SavedAnalysisVariation]) -> Int {
        var depth = 0
        var parent = variation.parentID
        var visited = Set<UUID>()
        while let id = parent, visited.insert(id).inserted,
            let ancestor = items.first(where: { $0.id == id })
        {
            depth += 1
            parent = ancestor.parentID
        }
        return depth
    }

    private func pgnVariation(
        _ item: SavedAnalysisVariation, in items: [SavedAnalysisVariation],
        relativeTo parent: SavedAnalysisVariation? = nil
    ) -> PGNVariation? {
        guard item.gameStartFEN == model.analysisStartFEN else { return nil }
        if let parent {
            let expectedPrefix = parent.prefixMoves + parent.continuationMoves
            guard item.prefixMoves == expectedPrefix else { return nil }
        } else {
            guard model.analysisMainlineMoves.starts(with: item.prefixMoves) else { return nil }
        }

        let nested =
            items
            .filter { $0.parentID == item.id }
            .compactMap { pgnVariation($0, in: items, relativeTo: item) }
        let ply = parent.map { item.prefixMoves.count - $0.prefixMoves.count } ?? item.prefixMoves.count
        return PGNVariation(startingPly: ply, moves: item.continuationMoves, variations: nested)
    }

    private var pgnVariations: [PGNVariation] {
        var items = variations
        if !model.explorerContinuationUCI.isEmpty {
            let current = SavedAnalysisVariation(
                id: UUID(),
                name: "Current analysis",
                parentID: activeParentID,
                gameStartFEN: model.explorerVariationStartFEN,
                prefixMoves: model.explorerVariationPrefixMoves,
                continuationMoves: model.explorerContinuationUCI,
                savedAt: Date()
            )
            let alreadySaved = items.contains {
                $0.parentID == current.parentID && $0.gameStartFEN == current.gameStartFEN
                    && $0.prefixMoves == current.prefixMoves && $0.continuationMoves == current.continuationMoves
            }
            if !alreadySaved { items.append(current) }
        }
        return
            items
            .filter { $0.parentID == nil }
            .compactMap { pgnVariation($0, in: items) }
    }

    private func rename(_ id: UUID, to name: String) {
        var updated = variations
        guard let index = updated.firstIndex(where: { $0.id == id }) else { return }
        updated[index].name = name
        persist(updated)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Position") {
                    Text(model.explorerOpening.map { "\($0.name) · \($0.eco)" } ?? "Unclassified position")
                        .font(.headline)
                    if let position = model.explorerPosition {
                        Text(position.fen).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                    }
                    Text(
                        model.explorerContinuationSAN.isEmpty
                            ? "No continuation selected." : model.explorerContinuationSAN.joined(separator: " ")
                    )
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    if !pgnVariations.isEmpty {
                        ShareLink(item: model.analysisPGN(variations: pgnVariations)) {
                            Label("Share PGN with variations", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                Section("Legal continuations") {
                    if model.explorerLegalMoves.isEmpty {
                        Text("No legal moves from this position.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.explorerLegalMoves, id: \.self) { move in
                            Button {
                                model.exploreOpeningMove(move)
                            } label: {
                                HStack {
                                    Text(model.explorerPosition?.san(move) ?? move.uci)
                                        .font(.system(.body, design: .monospaced))
                                    Spacer()
                                    Text(move.uci).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                Section("Save variation") {
                    TextField("Variation name", text: $variationName)
                    Button("Save Current Line") { saveVariation() }
                        .disabled(
                            variationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || model.explorerContinuationUCI.isEmpty)
                }
                Section("Saved variations") {
                    if variations.isEmpty {
                        Text("Saved branches will appear here. They remain separate from the main game until promoted.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(hierarchicalVariations) { variation in
                            VStack(alignment: .leading, spacing: 7) {
                                TextField(
                                    "Variation name",
                                    text: Binding(
                                        get: { variation.name },
                                        set: { rename(variation.id, to: $0) }
                                    ))
                                Text(variation.continuationMoves.joined(separator: " "))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                HStack {
                                    Button("Load Branch") {
                                        let loaded = model.loadExplorerVariation(
                                            startFEN: variation.gameStartFEN,
                                            prefixMoves: variation.prefixMoves,
                                            continuationMoves: variation.continuationMoves
                                        )
                                        if loaded { activeParentID = variation.id }
                                    }
                                    .buttonStyle(.bordered)
                                    Button("Promote to Main Line") {
                                        if variation.promote(on: model, confirm: model.confirmReplacement) { dismiss() }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    #if os(macOS)
                                    .disabled(!model.canImportGame)
                                    #endif
                                }
                            }
                            .padding(.leading, CGFloat(variationDepth(variation, in: variations)) * 16)
                            .padding(.vertical, 4)
                            .swipeActions {
                                Button(role: .destructive) {
                                    let removed = Set(
                                        descendantIDs(of: variation.id, in: variations).union([variation.id]))
                                    persist(variations.filter { !removed.contains($0.id) })
                                    if let activeParentID, removed.contains(activeParentID) {
                                        self.activeParentID = nil
                                    }
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                Section {
                    Text(
                        "Exploration is isolated from the active game. Promoting a branch replaces the main line; timed games restart both clocks from the configured starting time."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Analysis Variations")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Back") { model.undoOpeningExplorerMove() }
                        .disabled(model.explorerContinuationUCI.isEmpty)
                    Button("Reset") { model.resetOpeningExplorer() }
                }
            }
        }
    }
}

private struct RepertoireEntry: Codable, Identifiable {
    let id: UUID
    var name: String
    let fen: String
    let opening: String?
    let eco: String?
    let savedAt: Date
}

struct OpeningRepertoireView: View {
    @Bindable var model: GameModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("openingRepertoire.v1") private var storedEntries = "[]"
    @State private var entryName = ""

    private var entries: [RepertoireEntry] {
        guard let data = storedEntries.data(using: .utf8),
            let decoded = try? JSONDecoder().decode([RepertoireEntry].self, from: data)
        else { return [] }
        return decoded.sorted { $0.savedAt > $1.savedAt }
    }

    private func persist(_ entries: [RepertoireEntry]) {
        guard let data = try? JSONEncoder().encode(entries),
            let text = String(data: data, encoding: .utf8)
        else { return }
        storedEntries = text
    }

    private func saveCurrentPosition() {
        let name = entryName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let opening = model.record.fork(atPly: model.reviewPly ?? model.record.moves.count)?.opening
        var updated = entries
        updated.removeAll { $0.fen == model.position.fen }
        updated.append(
            RepertoireEntry(
                id: UUID(), name: name, fen: model.position.fen,
                opening: opening?.name, eco: opening?.eco, savedAt: Date()))
        persist(updated)
        entryName = ""
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Save current position") {
                    TextField("Repertoire line or position name", text: $entryName)
                    Button("Save Position") { saveCurrentPosition() }
                        .disabled(entryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text(model.record.opening.map { "\($0.name) · \($0.eco)" } ?? "Custom or unclassified position")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Saved repertoire") {
                    if entries.isEmpty {
                        ContentUnavailableView(
                            "No saved positions", systemImage: "books.vertical",
                            description: Text(
                                "Save a position from any game or imported PGN to build your personal repertoire."))
                    } else {
                        ForEach(entries) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.name).font(.headline)
                                        if let opening = entry.opening {
                                            Text([entry.eco, opening].compactMap { $0 }.joined(separator: " · "))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Button("Load") {
                                        guard let start = Position(fen: entry.fen),
                                            model.permitsReplacement(confirm: model.confirmReplacement)
                                        else { return }
                                        model.loadPosition(start)
                                        dismiss()
                                    }
                                    .buttonStyle(.bordered)
                                }
                                Text(entry.fen).font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            .padding(.vertical, 3)
                            .swipeActions {
                                Button(role: .destructive) {
                                    persist(entries.filter { $0.id != entry.id })
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button("Copy FEN") {
                                    #if os(macOS)
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(entry.fen, forType: .string)
                                    #else
                                    UIPasteboard.general.string = entry.fen
                                    #endif
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Opening Repertoire")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
    }
}

struct GameAnalysisPanel: View {
    let model: GameModel
    @State private var selectedPly: Int?

    private var counts: [(String, Int)] {
        ["Best", "Inaccuracy", "Mistake", "Blunder", "Unrated"].map { label in
            (label, model.moveAnalysis.filter { $0.classification == label }.count)
        }
    }

    private var ratedMoves: [MoveAnalysis] {
        model.moveAnalysis.filter { $0.classification != "Unrated" }
    }

    private var bestMoveRate: Int? {
        guard !ratedMoves.isEmpty else { return nil }
        let best = ratedMoves.filter { $0.classification == "Best" }.count
        return Int((Double(best) / Double(ratedMoves.count) * 100).rounded())
    }

    private var criticalMoments: [MoveAnalysis] {
        model.moveAnalysis
            .filter { $0.classification == "Mistake" || $0.classification == "Blunder" }
            .sorted { ($0.pawnLoss ?? 0) > ($1.pawnLoss ?? 0) }
            .prefix(3).map { $0 }
    }

    /// Repeated engine procedure explanations across the most consequential mistakes.
    private var keyLessons: [(text: String, count: Int)] {
        let grouped = Dictionary(grouping: criticalMoments.compactMap(\.lesson).filter { !$0.isEmpty }, by: { $0 })
        return grouped.map { (text: $0.key, count: $0.value.count) }
            .sorted { $0.count == $1.count ? $0.text < $1.text : $0.count > $1.count }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("GAME ANALYSIS")
                    .font(.system(size: 9, weight: .bold)).tracking(1.4)
                    .foregroundStyle(EpsilonPalette.amber)
                Spacer()
                if model.isAnalyzing {
                    Button("Stop") { model.stopAnalysis() }.font(.caption)
                } else {
                    Button(model.moveAnalysis.isEmpty ? "Analyze" : "Re-analyze") {
                        model.startAnalysis()
                    }
                    .font(.caption)
                    .disabled(model.record.moves.isEmpty)
                }
            }
            if model.isAnalyzing {
                ProgressView(value: Double(model.analysisProgress), total: Double(max(1, model.analysisTotal)))
                Text("Analyzing position \(model.analysisProgress) of \(model.analysisTotal) · fixed depth 4")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let error = model.analysisError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red)
            }
            if !model.moveAnalysis.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.result?.description ?? "Game reviewed")
                                .font(.system(size: 12, weight: .semibold))
                            Text("\(model.moveAnalysis.count) moves analyzed")
                                .font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let accuracy = model.estimatedAccuracy {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(accuracy)%").font(
                                    .system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                                Text("Game accuracy estimate").font(.system(size: 8)).foregroundStyle(.secondary)
                            }
                        }
                        if let rate = bestMoveRate {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(rate)%").font(
                                    .system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                                Text("Best-move rate").font(.system(size: 8)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !model.playerAccuracy.isEmpty {
                        HStack {
                            ForEach(PieceColor.allCases, id: \.self) { side in
                                let score = model.playerAccuracy[side].map { "\($0)%" } ?? "Unrated"
                                Text("\(side.name) · \(score)")
                                    .font(.headline.monospacedDigit())
                                    .frame(maxWidth: .infinity)
                                    .accessibilityLabel("\(side.name) estimated accuracy, \(score)")
                            }
                        }
                    }
                    if !criticalMoments.isEmpty {
                        Text("KEY MOMENTS").font(.system(size: 8, weight: .bold)).tracking(1.2).foregroundStyle(
                            EpsilonPalette.amber)
                        ForEach(criticalMoments) { moment in
                            Button {
                                model.reviewMove(moment.ply)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 7) {
                                        Text("Move \(moment.ply)").font(.system(size: 9, design: .monospaced))
                                        Text(moment.san).font(.system(size: 9, weight: .semibold, design: .monospaced))
                                        Text(moment.classification).font(.system(size: 9))
                                        Spacer()
                                        if let loss = moment.pawnLoss {
                                            Text(String(format: "-%.2f", loss)).font(
                                                .system(size: 9, design: .monospaced))
                                        }
                                        Image(systemName: "arrow.up.right").font(.system(size: 8))
                                    }
                                    if let best = moment.bestMove, best != moment.san {
                                        Text("Engine preferred \(best).")
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(EpsilonPalette.amber)
                                    }
                                    if let lesson = moment.lesson {
                                        Text(lesson)
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .foregroundStyle(.primary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    if !keyLessons.isEmpty {
                        Text("RECURRING ENGINE LESSONS")
                            .font(.system(size: 8, weight: .bold)).tracking(1.2)
                            .foregroundStyle(EpsilonPalette.amber)
                        ForEach(Array(keyLessons.enumerated()), id: \.offset) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                Text("\(entry.element.count)×")
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Text(entry.element.text)
                                    .font(.system(size: 9))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if model.estimatedAccuracy != nil {
                        Text(
                            "Each player’s estimated accuracy uses the harmonic mean of expected score retained on their rated moves. The game estimate includes both sides."
                        )
                        .font(.system(size: 8)).foregroundStyle(.secondary)
                    } else {
                        Text(
                            "Accuracy estimate requires calibrated Epsilon analysis at depth 4 and comparable numeric evaluations. Best-move rate is only the share of numerically rated moves classified Best."
                        )
                        .font(.system(size: 8)).foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(EpsilonPalette.background, in: RoundedRectangle(cornerRadius: 9))
                HStack(spacing: 10) {
                    ForEach(["Best", "Inaccuracy", "Mistake", "Blunder", "Unrated"], id: \.self) { label in
                        let count = model.moveAnalysis.filter { $0.classification == label }.count
                        VStack(spacing: 2) {
                            Text("\(count)").font(.headline.monospacedDigit())
                            Text(label).font(.system(size: 8)).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(9)
                .background(EpsilonPalette.elevated, in: RoundedRectangle(cornerRadius: 10))
                if !model.evaluationGraph.isEmpty {
                    Chart {
                        RuleMark(y: .value("Equal position", 0))
                            .foregroundStyle(.secondary.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        ForEach(model.evaluationGraph) { point in
                            LineMark(
                                x: .value("Ply", point.ply),
                                y: .value("White advantage", point.whiteScore)
                            )
                            .interpolationMethod(.linear)
                            PointMark(
                                x: .value("Ply", point.ply),
                                y: .value("White advantage", point.whiteScore)
                            )
                            .symbolSize(selectedPly == point.ply ? 45 : 16)
                        }
                    }
                    .chartXScale(domain: 0...max(1, model.record.moves.count))
                    .chartXAxisLabel("Ply")
                    .chartYAxisLabel("White advantage (pawns)")
                    .chartXSelection(value: $selectedPly)
                    .frame(height: 150)
                    .onChange(of: selectedPly) { _, ply in
                        if let ply { model.reviewMove(ply) }
                    }
                    Text("Select a point to review that position. Mate scores are omitted from the numeric graph.")
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                }
                ForEach(model.moveAnalysis) { item in
                    Button {
                        model.reviewMove(item.ply)
                    } label: {
                        HStack(spacing: 8) {
                            Text(item.san).font(.system(.caption, design: .monospaced).weight(.semibold))
                                .frame(width: 42, alignment: .leading)
                            Text(item.classification)
                                .font(.caption)
                                .foregroundStyle(
                                    item.classification == "Blunder"
                                        ? .red
                                        : (item.classification == "Mistake"
                                            ? .orange : (item.classification == "Inaccuracy" ? .yellow : .secondary)))
                            Spacer()
                            if let loss = item.pawnLoss {
                                Text(String(format: "%.2f", loss) + " pawns")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(item.evaluation ?? "—")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            if let best = item.bestMove {
                                Text("Best: \(best)")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(EpsilonPalette.amber)
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                }
                Text(
                    "Engine estimates at fixed depth 4. Mate scores and positions without comparable numeric evaluations are left unrated; classifications are approximate, not an accuracy score."
                )
                .font(.system(size: 9)).foregroundStyle(.secondary)
            } else if !model.isAnalyzing {
                Text(
                    "Analyze this game to review engine evaluations and estimated move quality. The live game and clocks are not modified."
                )
                .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(13)
        .background(EpsilonPalette.elevated, in: RoundedRectangle(cornerRadius: 13))
    }
}
