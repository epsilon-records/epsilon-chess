#if os(macOS)
import AppKit
import SwiftUI
import ChessCore

enum NewGameChoice: CaseIterable {
    case white, black, local

    @MainActor
    func start(on model: GameModel, confirm: () -> Bool) {
        guard model.permitsReplacement(confirm: confirm) else { return }
        switch self {
        case .white: model.newGame(as: .white)
        case .black: model.newGame(as: .black)
        case .local: model.newLocalGame()
        }
    }
}

enum GameAction: Equatable {
    case newGame(NewGameChoice)
    case match, tournament, gallery, library, importPGN, loadFEN
    case pastePGN, practice, consensus
    case savePGN, saveFEN, copyPGN, copyFEN, replayLink, positionLink
    case analyze, explore, repertoire, resign, editBoard
}

/// Every app-specific shortcut in the menu bar, kept together so tests can catch collisions.
enum GameShortcut: CaseIterable {
    case newWhite, newBlack, openPGN, savePGN, copyPGN, copyFEN
    case undo, redo, resign, start, previous, next, latest
    case flip, hint, analyze

    var keys: KeyboardShortcut {
        switch self {
        case .newWhite: return KeyboardShortcut("n")
        case .newBlack: return KeyboardShortcut("n", modifiers: [.command, .shift])
        case .openPGN: return KeyboardShortcut("o")
        case .savePGN: return KeyboardShortcut("s")
        case .copyPGN: return KeyboardShortcut("c", modifiers: [.command, .option])
        case .copyFEN: return KeyboardShortcut("c", modifiers: [.command, .shift])
        case .undo: return KeyboardShortcut("z")
        case .redo: return KeyboardShortcut("z", modifiers: [.command, .shift])
        case .resign: return KeyboardShortcut("r", modifiers: [.command, .option])
        case .start: return KeyboardShortcut(.leftArrow, modifiers: [.command, .option])
        case .previous: return KeyboardShortcut(.leftArrow)
        case .next: return KeyboardShortcut(.rightArrow)
        case .latest: return KeyboardShortcut(.rightArrow, modifiers: [.command, .option])
        case .flip: return KeyboardShortcut("f", modifiers: [.command, .option])
        case .hint: return KeyboardShortcut("h", modifiers: [.command, .shift])
        case .analyze: return KeyboardShortcut("a", modifiers: [.command, .shift])
        }
    }
}

/// Game-menu navigation through the recorded moves.
enum HistoryStep: CaseIterable {
    case start, previous, next, latest

    var title: String {
        switch self {
        case .start: return "Starting Position"
        case .previous: return "Previous Move"
        case .next: return "Next Move"
        case .latest: return "Latest Position"
        }
    }

    var shortcut: GameShortcut {
        switch self {
        case .start: return .start
        case .previous: return .previous
        case .next: return .next
        case .latest: return .latest
        }
    }

    /// The ply to show, or nil when the step is unavailable.
    @MainActor
    func target(in model: GameModel) -> Int? {
        guard model.canOpenAnalysis else { return nil }
        let count = model.record.moves.count
        let ply = model.reviewPly ?? count
        let target: Int
        switch self {
        case .start: target = 0
        case .previous: target = ply - 1
        case .next: target = ply + 1
        case .latest: target = count
        }
        return target != ply && (0...count).contains(target) ? target : nil
    }

    @MainActor
    func perform(on model: GameModel) {
        perform(on: model, event: NSApp?.currentEvent, responder: NSApp?.keyWindow?.firstResponder)
    }

    @MainActor
    func perform(on model: GameModel, event: NSEvent?, responder: NSResponder?) {
        // Preserve the original modifiers and the user's AppKit key bindings.
        if let event, event.type == .keyDown, let editor = responder as? NSTextView {
            editor.interpretKeyEvents([event])
            return
        }
        if let ply = target(in: model) { model.reviewMove(ply) }
    }
}

struct GameDialogs {
    var positionNote = false

    @MainActor
    func context(for model: GameModel, sheetOpen: Bool, present: @escaping (GameAction) -> Void) -> GameContext? {
        guard !sheetOpen, !positionNote else { return nil }
        return GameContext(
            model: model, present: present,
            canUndo: MoveHistoryCommand.undo.isAvailable(on: model),
            canRedo: MoveHistoryCommand.redo.isAvailable(on: model))
    }
}

struct GameContext {
    let model: GameModel
    let present: (GameAction) -> Void
    // Publish these values with the scene. The model reference alone stays
    // identical through both the engine reply and the subsequent Undo.
    let canUndo: Bool
    let canRedo: Bool
}

private struct GameKey: FocusedValueKey {
    typealias Value = GameContext
}

private struct BoardActionsKey: FocusedValueKey {
    typealias Value = [[BoardMenuAction]]
}

private struct BoardModelKey: FocusedValueKey {
    typealias Value = GameModel
}

extension FocusedValues {
    var boardActions: [[BoardMenuAction]]? {
        get { self[BoardActionsKey.self] }
        set { self[BoardActionsKey.self] = newValue }
    }

    var boardModel: GameModel? {
        get { self[BoardModelKey.self] }
        set { self[BoardModelKey.self] = newValue }
    }

    var game: GameContext? {
        get { self[GameKey.self] }
        set { self[GameKey.self] = newValue }
    }
}

/// The toolbar's New Game menu. File owns the shortcuts, so they respect open dialogs.
struct NewGameChoices: View {
    let game: GameContext?

    var body: some View {
        Group {
            Button("Play as White") { game?.present(.newGame(.white)) }
            Button("Play as Black") { game?.present(.newGame(.black)) }
            Button("Local Two-Player Game") { game?.present(.newGame(.local)) }
        }.disabled(game?.model.canImportGame != true)
        Button("Board Editor…") { game?.present(.editBoard) }
            .disabled(game?.model.editorSession == nil)
        Button("Computer vs Computer…") { game?.present(.match) }
    }
}

struct DrawClaimMenu: View {
    let model: GameModel

    var body: some View {
        Menu {
            ForEach(model.availableClaims, id: \.self) { claim in
                Button(title(for: claim)) { model.claimDraw(claim) }
            }
        } label: {
            Label("Claim Draw", systemImage: "equal.circle")
        }
        .disabled(model.availableClaims.isEmpty)
        .help("Claim a draw now or name an intended move without playing it.")
    }

    private func title(for claim: DrawClaim) -> String {
        if let uci = claim.uci, let move = model.position.legalMoves().first(where: { $0.uci == uci }) {
            return "Intended \(model.position.san(move)) (\(uci)) · \(claim.reason)"
        }
        return "Claim now · \(claim.reason)"
    }
}

@MainActor
struct GameCommands: Commands {
    @AppStorage("automaticCommentary") private var automaticCommentary = true
    @FocusedValue(\.boardModel) private var boardModel
    @FocusedValue(\.boardActions) private var boardActions
    @FocusedValue(\.game) private var game
    @Bindable private var settings = AppSettings.shared
    private var model: GameModel? { game?.model }
    private let textEditing = TextEditing.shared
    private static let help = URL(string: "https://github.com/epsilon-records/epsilon-chess#game-controls")!

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Group {
                Group {
                    Button("New Game as White") { game?.present(.newGame(.white)) }
                        .keyboardShortcut(GameShortcut.newWhite.keys)
                    Button("New Game as Black") { game?.present(.newGame(.black)) }
                        .keyboardShortcut(GameShortcut.newBlack.keys)
                    Button("New Two-Player Game") { game?.present(.newGame(.local)) }
                }.disabled(model?.canImportGame != true)
                Divider()
                Group {
                    Button("Open PGN…") { game?.present(.importPGN) }
                        .keyboardShortcut(GameShortcut.openPGN.keys)
                    Button("Load FEN Position…") { game?.present(.loadFEN) }
                }.disabled(model?.canImportGame != true)
                Button("Game Library…") { game?.present(.library) }
                Divider()
                Button("Save PGN…") { game?.present(.savePGN) }
                    .keyboardShortcut(GameShortcut.savePGN.keys)
                Button("Save FEN…") { game?.present(.saveFEN) }
                Menu("Share") {
                    Button("Copy Read-only Replay Link") { game?.present(.replayLink) }
                    Button("Copy Position Link") { game?.present(.positionLink) }
                }
            }.disabled(game == nil)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(MoveHistoryCommand.undo.title(editingText: textEditing.isActive)) {
                MoveHistoryCommand.undo.perform(on: model)
            }
            .keyboardShortcut(GameShortcut.undo.keys)
            .disabled(!textEditing.isActive && game?.canUndo != true)
            Button(MoveHistoryCommand.redo.title(editingText: textEditing.isActive)) {
                MoveHistoryCommand.redo.perform(on: model)
            }
            .keyboardShortcut(GameShortcut.redo.keys)
            .disabled(!textEditing.isActive && game?.canRedo != true)
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy PGN") { game?.present(.copyPGN) }
                .keyboardShortcut(GameShortcut.copyPGN.keys)
                .disabled(game == nil)
            Button("Paste PGN") { game?.present(.pastePGN) }
                .disabled(model?.canImportGame != true)
            Button("Copy FEN") { game?.present(.copyFEN) }
                .keyboardShortcut(GameShortcut.copyFEN.keys)
                .disabled(game == nil)
        }
        CommandMenu("Game") {
            Button("Computer vs Computer…") { game?.present(.match) }.disabled(game == nil)
            Button("Board Editor…") { game?.present(.editBoard) }
                .disabled(model?.editorSession == nil)
            if let model { TimeControlPicker(model: model).pickerStyle(.menu) }
            Divider()
            Menu("Commentary") {
                Toggle("Automatic Speech", isOn: $automaticCommentary)
                    .disabled(model?.permitsCommentary != true)
                Button("Start GM Commentary") { model?.commentary.start() }
                    .disabled(model?.permitsCommentary != true)
                Button("Captions Only") { model?.commentary.start(speak: false) }
                    .disabled(model?.permitsCommentary != true)
                Button("Stop") { model?.commentary.stop() }
                    .disabled(model?.commentary.enabled != true)
            }
            if let model { DrawClaimMenu(model: model) }
            Button("Offer Draw") { model?.offerDraw() }
                .disabled(model?.canOfferDraw != true)
            Button(settings.confirmResign ? "Resign…" : "Resign") { game?.present(.resign) }
                .keyboardShortcut(GameShortcut.resign.keys)
                .disabled(model?.canResign != true)
            if model?.isBetweenMatchGames == true {
                Button("Next Game") { model?.advanceEngineMatch() }
            }
            Button("Stop Match") { model?.requestMatchStop(confirmDiscard: confirmDiscardMatch) }
                .disabled(model?.isEngineMatchRunning != true)
            Divider()
            ForEach(HistoryStep.allCases, id: \.self) { step in
                Button(step.title) { if let model { step.perform(on: model) } }
                    .keyboardShortcut(step.shortcut.keys)
                    .disabled(model.flatMap { step.target(in: $0) } == nil)
            }
            Button(model?.isBetweenMatchGames == true ? "Final Position" : "Resume Live Game") {
                model?.reviewMove(nil)
            }
            .disabled(model?.isReviewing != true)
            Menu("Annotate") {
                let groups = boardActions ?? []
                ForEach(groups.indices, id: \.self) { index in
                    if index > 0 { Divider() }
                    ForEach(groups[index]) { action in
                        Button(action.title) { action.perform() }.disabled(!action.isEnabled)
                    }
                }
            }.disabled(game == nil || boardActions == nil)
            Divider()
            Button("Compare Engines…") { game?.present(.consensus) }
                .disabled(model?.canCompareEngines != true)
            Button("Chess Practice…") { game?.present(.practice) }
                .disabled(model?.canPractice != true)
            Button("Engine Tournament…") { game?.present(.tournament) }.disabled(game == nil)
            Button("Engine Gallery…") { game?.present(.gallery) }.disabled(game == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Flip Board") { boardModel?.flipped.toggle() }
                .keyboardShortcut(GameShortcut.flip.keys)
                .disabled(boardModel == nil)
            Picker("Board Perspective", selection: $settings.boardPerspective) {
                ForEach(BoardPerspective.allCases) { mode in Text(mode.name).tag(mode) }
            }.pickerStyle(.menu).disabled(boardModel == nil)
        }
        CommandMenu("Analysis") {
            Button("Hint") { model?.requestHint() }
                .keyboardShortcut(GameShortcut.hint.keys)
                .disabled(model?.canRequestHint != true)
            Button("Analyze Game…") { game?.present(.analyze) }
                .keyboardShortcut(GameShortcut.analyze.keys)
                .disabled(model?.canOpenAnalysis != true)
            Divider()
            Button("Opening Explorer…") { game?.present(.explore) }.disabled(game == nil)
            Button("Repertoire…") { game?.present(.repertoire) }.disabled(game == nil)
        }
        CommandGroup(replacing: .help) {
            Link("Epsilon Chess Help", destination: Self.help)
        }
    }
}
#endif
