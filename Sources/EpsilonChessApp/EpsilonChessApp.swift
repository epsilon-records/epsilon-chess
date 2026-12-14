import AppKit
import ChessCore
import SwiftUI

@main
struct EpsilonChessApp: App {
    @State private var model = GameModel()

    init() {
        // Needed when launched with `swift run`, so the window comes to the front and takes keyboard focus.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("Epsilon Chess") {
            ContentView(model: model)
                .frame(minWidth: 1120, minHeight: 760)
                .onAppear { NSApplication.shared.activate(ignoringOtherApps: true) }
        }
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("Toggle Full Screen") {
                    NSApplication.shared.keyWindow?.toggleFullScreen(nil)
                }
                .keyboardShortcut("f", modifiers: [.control, .command])
            }
            CommandGroup(replacing: .newItem) {
                Button("New Game as White") { model.newGame(as: .white) }
                    .keyboardShortcut("n")
                Button("New Game as Black") { model.newGame(as: .black) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Take Back Move") { model.undo() }
                    .keyboardShortcut("z")
                    .disabled(!model.canUndo)
            }
            CommandMenu("Game") {
                Button("Offer Draw") { model.offerDraw() }
                    .keyboardShortcut("d", modifiers: [.command, .option])
                    .disabled(!model.canOfferDraw)
                Button("Resign") { model.resign() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(!model.canResign)
                Button("Hint") { model.requestHint() }
                    .keyboardShortcut("h", modifiers: [.command, .option])
                    .disabled(!model.isHumanTurn)
                Button("Flip Board") { model.flipped.toggle() }
                    .keyboardShortcut("f", modifiers: [.command, .option])
            }
        }

        Settings {
            SettingsView(settings: AppSettings.shared)
        }
    }
}
