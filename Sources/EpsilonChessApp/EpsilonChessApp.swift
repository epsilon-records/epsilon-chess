import ChessCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

#if os(macOS)
@main
@MainActor
enum DesktopLauncher {
    enum Interface: String, Equatable {
        case rune, swiftUI

        static let preferenceKey = "desktopInterface"

        init(arguments: [String], defaults: UserDefaults = .standard) {
            // Always allow recovery without loading the optional Rune library.
            if arguments.contains("--swiftui") {
                self = .swiftUI
            } else {
                self = defaults.string(forKey: Self.preferenceKey) == Self.rune.rawValue ? .rune : .swiftUI
            }
        }
    }

    static func main() {
        DesktopSession.start()
        switch Interface(arguments: CommandLine.arguments) {
        case .rune: RuneDesktop.run()
        case .swiftUI: EpsilonChessApp.main()
        }
    }
}
#endif
#if !os(macOS)
@main
#endif
struct EpsilonChessApp: App {
    @State private var model = GameModel(competitive: false)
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
        .defaultSize(width: 1240, height: 820)
        .commands { GameCommands() }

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
                NSApplication.shared.activate(ignoringOtherApps: true)
                #if DEBUG
                prepareWindowCapture(model: model)
                #endif
            }
            #endif
    }
}
