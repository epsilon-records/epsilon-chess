import ChessCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

#if os(macOS)
@main
@MainActor
enum DesktopLauncher {
    static func main() {
        DesktopSession.start()
        EpsilonChessApp.main()
    }
}
#endif
#if !os(macOS)
@main
#endif
struct EpsilonChessApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(DesktopLifecycle.self) private var lifecycle
    @State private var model = GameModel(competitive: false, recoveryURL:
        URL.applicationSupportDirectory.appending(path: "Epsilon Chess/library-recovery.json"))
    #else
    @State private var model = GameModel(competitive: false)
    #endif
    @State private var settings = AppSettings.shared

    #if os(macOS)
    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("Epsilon Chess", id: "game") {
            gameView
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1240, height: 820)
        .commands { GameCommands() }

        MenuBarExtra("Epsilon Chess", systemImage: "checkerboard.rectangle") {
            MatchStatusMenu(model: model)
        }

        Settings {
            SettingsView(settings: settings)
                .preferredColorScheme(settings.appearanceMode.colorScheme)
        }
        #else
        WindowGroup("Epsilon Chess") { gameView }
        #endif
    }

    private var gameView: some View {
        ContentView(model: model)
            .preferredColorScheme(settings.appearanceMode.colorScheme)
            #if os(macOS)
            .frame(minWidth: 880, minHeight: 620)
            .onAppear {
                lifecycle.model = model
                NSApplication.shared.activate(ignoringOtherApps: true)
                #if DEBUG
                prepareWindowCapture(model: model)
                #endif
            }
            #endif
    }
}

#if os(macOS)
@MainActor
private struct MatchStatusMenu: View {
    let model: GameModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let status = model.matchMenuStatus { Text(status) }
        if model.tournament.isRunning { Text("Engine Tournament running") }
        Button("Show Epsilon Chess") {
            openWindow(id: "game")
            NSApp.activate()
        }
        if model.isBetweenMatchGames {
            Button("Start Next Game") { model.advanceEngineMatch() }
        }
        Divider()
        Button("Quit Epsilon Chess") { NSApp.terminate(nil) }
    }
}
#endif
