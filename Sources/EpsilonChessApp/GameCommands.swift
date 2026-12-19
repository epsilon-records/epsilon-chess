#if os(macOS)
import SwiftUI
import ChessCore

enum GameAction {
    case match, tournament, gallery, library, importPGN, loadFEN
    case pastePGN, practice, consensus
    case savePGN, saveFEN, copyPGN, copyFEN, replayLink, positionLink
    case analyze, explore, repertoire, resign, editBoard
}

struct GameContext {
    let model: GameModel
    let present: (GameAction) -> Void
}

private struct GameKey: FocusedValueKey {
    typealias Value = GameContext
}

private struct BoardModelKey: FocusedValueKey {
    typealias Value = GameModel
}

extension FocusedValues {
    var boardModel: GameModel? {
        get { self[BoardModelKey.self] }
        set { self[BoardModelKey.self] = newValue }
    }

    var game: GameContext? {
        get { self[GameKey.self] }
        set { self[GameKey.self] = newValue }
    }
}

struct NewGameChoices: View {
    let game: GameContext?

    var body: some View {
        Button("Play as White") { game?.model.newGame(as: .white) }
            .keyboardShortcut("n")
        Button("Play as Black") { game?.model.newGame(as: .black) }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        Button("Local Two-Player Game") { game?.model.newLocalGame() }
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
    @FocusedValue(\.boardModel) private var boardModel
    @FocusedValue(\.game) private var game
    @Bindable private var settings = AppSettings.shared
    private var model: GameModel? { game?.model }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Group {
                Group {
                    Button("Import PGN…") { game?.present(.importPGN) }.keyboardShortcut("o")
                    Button("Load FEN Position…") { game?.present(.loadFEN) }
                }.disabled(model?.canImportGame != true)
                Button("Game Library…") { game?.present(.library) }
                Divider()
                Button("Export PGN…") { game?.present(.savePGN) }
                Button("Export FEN…") { game?.present(.saveFEN) }
                Menu("Share") {
                    Button("Copy Read-only Replay Link") { game?.present(.replayLink) }
                    Button("Copy Position Link") { game?.present(.positionLink) }
                }
            }.disabled(game == nil)
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy PGN") { game?.present(.copyPGN) }.disabled(game == nil)
            Button("Paste PGN") { game?.present(.pastePGN) }
                .disabled(model?.canImportGame != true)
            Button("Copy FEN") { game?.present(.copyFEN) }.disabled(game == nil)
        }
        CommandMenu("Game") {
            NewGameChoices(game: game).disabled(game == nil)
            if let model { TimeControlPicker(model: model).pickerStyle(.menu) }
            Divider()
            Button("Take Back Move") { model?.undo() }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(model?.canUndo != true)
            if let model { DrawClaimMenu(model: model) }
            Button("Offer Draw") { model?.offerDraw() }
                .disabled(model?.canOfferDraw != true)
            Button(settings.confirmResign ? "Resign…" : "Resign") { game?.present(.resign) }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(model?.canResign != true)
            Button("Stop Match") { model?.stopEngineMatch() }
                .disabled(model?.isEngineMatchRunning != true)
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
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(boardModel == nil)
            Picker("Board Perspective", selection: $settings.boardPerspective) {
                ForEach(BoardPerspective.allCases) { mode in Text(mode.name).tag(mode) }
            }.pickerStyle(.menu).disabled(boardModel == nil)
        }
        CommandMenu("Analysis") {
            Button("Hint") { model?.requestHint() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(model?.canRequestHint != true)
            Button("Analyze Game…") { game?.present(.analyze) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(model?.canOpenAnalysis != true)
            Divider()
            Button("Opening Explorer…") { game?.present(.explore) }.disabled(game == nil)
            Button("Repertoire…") { game?.present(.repertoire) }.disabled(game == nil)
        }
    }
}
#endif
