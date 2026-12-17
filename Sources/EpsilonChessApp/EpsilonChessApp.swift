import ChessCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

@main
struct EpsilonChessApp: App {
    @State private var model = GameModel(competitive: false)
    @State private var settings = AppSettings.shared

    #if os(macOS)
    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }
    #endif

    var body: some Scene {
        WindowGroup("Epsilon Chess") {
            ContentView(model: model)
                .preferredColorScheme(settings.appearanceMode.colorScheme)
                #if os(macOS)
                .frame(minWidth: 1240, minHeight: 820)
                .onAppear { NSApplication.shared.activate(ignoringOtherApps: true) }
                #endif
        }
        #if os(macOS)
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
                Button("New Local Two-Player Game") { model.newLocalGame() }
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

        #endif
        #if os(macOS)
        Settings {
            SettingsView(settings: settings)
        }
        #endif
    }
}
