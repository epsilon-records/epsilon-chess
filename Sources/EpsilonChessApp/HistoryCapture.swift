#if os(macOS) && DEBUG
import AppKit
import ChessCore

/// Only active on the disposable desktop used for CI window captures.
@MainActor
enum HistoryCapture {
    static var enabled: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["GITHUB_ACTIONS"] == "true" && environment["EPSILON_CAPTURE_OVERFLOW"] == "1"
    }

    static func prepare(_ model: GameModel) {
        AppSettings.shared.liveQuality = false
        model.preferredTimeControl = TimeControl(minutes: 0.15)
        model.newLocalGame()
        // Each pawn pair changes the position before another knight round trip.
        for pair in ["a2a3 a7a6", "b2b3 b7b6", "c2c3 c7c6", "d2d3 d7d6",
                     "e2e3 e7e6", "h2h3 h7h6", "a3a4 a6a5", "b3b4 b6b5"] {
            for uci in ("g1f3 g8f6 f3g1 f6g8 " + pair).split(separator: " ") {
                guard let move = model.position.legalMoves().first(where: { $0.uci == uci }) else {
                    fatalError("Illegal capture sample move: \(uci)")
                }
                model.play(move)
            }
        }
        precondition(model.record.moves.count == 48)
    }

    static func stepBack(in window: NSWindow, model: GameModel) {
        let arrow = "\u{F702}"
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: arrow,
            charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: 123) else {
            fatalError("Could not create left arrow event")
        }
        window.sendEvent(event)
        precondition(model.reviewPly == 47, "Focused history did not handle left arrow")
        precondition(model.status == "White’s move 24")
        if window.frame.width > 960 {
            window.sendEvent(event)
            precondition(model.reviewPly == 46 && model.status == "Black’s move 23")
        }
        precondition(model.clockRunning(.white) && (model.timeLeft(.white) ?? 10) < 10)
    }
}
#endif
