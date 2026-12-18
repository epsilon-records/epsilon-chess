#if os(macOS)
import AppKit
import SwiftUI
import ChessCore

/// Native accessory sheets share the live model. Schedule presentation after
/// the Rune callback returns so AppKit cannot reenter the Rust input handler.
@MainActor
final class RunePanels {
    private var window: NSWindow?

    func show(_ action: String, game: GameModel) {
        if let window, window.attachedSheet != nil {
            window.makeKeyAndOrderFront(nil)
            return
        }
        window?.close()
        let panel = NSWindow(contentViewController: NSHostingController(
            rootView: RunePanel(action: action, game: game) { [weak self] in self?.window?.close() }))
        panel.title = "Epsilon Chess · " + action
        panel.setContentSize(NSSize(width: 940, height: 680))
        panel.isReleasedWhenClosed = false
        panel.center()
        window = panel
        panel.makeKeyAndOrderFront(nil)
    }
}

private struct RunePanel: View {
    let action: String
    let game: GameModel
    let finish: () -> Void
    @State private var presented = false

    var body: some View {
        VStack {
            HStack {
                Text(game.status)
                Spacer()
                Button("Flip") { game.flipped.toggle() }
                Picker("Perspective", selection: Binding(
                    get: { AppSettings.shared.boardPerspective },
                    set: { AppSettings.shared.boardPerspective = $0 }
                )) {
                    ForEach(BoardPerspective.allCases, id: \.self) { Text($0.name).tag($0) }
                }.frame(width: 270)
                if action != "Board" {
                    Button(action) { presented = true }
                }
            }
            if action == "Board" { CommentaryBar(model: game) }
            HStack {
                BoardView(model: game)
                SidePanel(model: game).frame(width: 310)
            }
            if let choices = game.promotionChoices {
                HStack {
                    ForEach(choices, id: \.uci) { move in
                        Button(move.promotion?.name ?? move.uci) {
                            game.promotionChoices = nil
                            game.choosePromotion(move)
                        }
                    }
                }
            } else if game.pendingMove != nil {
                HStack {
                    Button("Confirm") { game.confirmPendingMove() }
                    Button("Cancel") { game.cancelPendingMove() }
                }
            }
        }
        .padding()
        .frame(minWidth: 850, minHeight: 610)
        .onAppear { presented = action != "Board" }
        .sheet(isPresented: $presented, onDismiss: {
            if action == "Coach" { game.reviewMove(nil) }
            finish()
        }) {
            switch action {
            case "Library": GameLibraryView(model: game).frame(minWidth: 520, minHeight: 480)
            case "Setup": EngineMatchView(model: game)
            case "Event": EngineTournamentView()
            case "Gallery": EngineGalleryView()
            case "Settings": SettingsView(settings: AppSettings.shared)
            case "Coach": AnalysisScreen(model: game).frame(minWidth: 860, minHeight: 600)
            case "Explorer": OpeningExplorerView(model: game).frame(minWidth: 460, minHeight: 480)
            default: OpeningRepertoireView(model: game).frame(minWidth: 460, minHeight: 480)
            }
        }
    }
}
#endif
