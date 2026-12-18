#if os(macOS) && DEBUG
import AppKit
import ChessCore

/// Used only by the disposable macOS validation runner. Exercise the same
/// window, local game, clocks and Game submenu as an interactive session.
@MainActor
func prepareWindowCapture(model: GameModel) {
    let environment = ProcessInfo.processInfo.environment
    guard environment["GITHUB_ACTIONS"] == "true",
          let marker = environment["EPSILON_CAPTURE_MARKER"] else { return }
    let compact = environment["EPSILON_CAPTURE_SIZE"] == "960"
    AppSettings.shared.appearanceMode = compact ? .dark : .light
    model.preferredTimeControl = TimeControl(minutes: 5, increment: 0)
    model.newLocalGame()
    for uci in ["e2e4", "e7e5", "g1f3", "b8c6"] {
        guard let move = model.position.legalMoves().first(where: { $0.uci == uci }) else { return }
        model.play(move)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        guard let window = NSApp.mainWindow else { return }
        let size = compact ? NSSize(width: 960, height: 700) : NSSize(width: 1240, height: 820)
        window.minSize = size
        window.setFrame(NSRect(origin: .zero, size: size), display: true)
        window.center()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard let menu = NSApp.mainMenu?.item(withTitle: "Game")?.submenu else { return }
            guard let screen = window.screen else { return }
            let frame = window.frame
            let region = [frame.minX, screen.frame.maxY - frame.maxY, frame.width, frame.height]
                .map { String(Int($0)) }.joined(separator: ",")
            let metadata = "\(window.windowNumber) \(region) \(screen.frame.contains(frame))\n"
            try? metadata.write(toFile: marker, atomically: true, encoding: .utf8)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                menu.popUp(positioning: nil, at: NSPoint(x: window.frame.minX + 220,
                                                        y: window.frame.maxY), in: nil)
            }
        }
    }
}
#endif
