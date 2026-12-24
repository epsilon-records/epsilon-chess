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

    // A legal game down to rook versus king. The final quiet move lets
    // both live play and review display the same 15 and 14 captures.
    static let crowdedMoves = """
        g2g3 g7g5 f2f4 g5f4 g3f4 e7e5 f4e5 f8a3 b1a3 f7f5
        e5f6 d8f6 h2h4 f6f1 e1f1 b7b5 a3b5 d7d6 b5c7 e8d7
        c7a8 d7c6 a8b6 a7b6 g1h3 c8h3 h1h3 h7h5 a1b1 b8d7
        c2c3 c6d5 e2e4 d5e4 d1h5 h8h5 h3d3 h5h4 d3d6 g8f6
        d6f6 d7f6 d2d3 e4d3 c3c4 h4c4 a2a4 c4a4 c1d2 d3d2
        b2b4 a4b4 b1b4 f6e4 b4b6 e4f6 b6f6 d2e3
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init)

    static func prepareCaptures(_ model: GameModel, review: Bool) {
        AppSettings.shared.liveQuality = false
        model.preferredTimeControl = nil
        model.newLocalGame()
        for uci in crowdedMoves {
            guard let move = model.position.legalMoves().first(where: { $0.uci == uci }) else {
                fatalError("Illegal crowded sample move: \(uci)")
            }
            model.play(move)
        }
        if review { model.reviewMove(crowdedMoves.count - 1) }
        let summary = CaptureSummary(record: model.record, ply: model.reviewPly ?? model.record.moves.count)
        precondition(model.isReviewing == review && summary.lead(for: .white) == 5)
        precondition(summary.pieces(for: .white).count == 15 && summary.pieces(for: .black).count == 14)
    }

    static func prepare(_ model: GameModel) {
        AppSettings.shared.liveQuality = false
        model.preferredTimeControl = TimeControl(minutes: 0.15)
        model.newLocalGame()
        // Each pawn pair changes the position before another knight round trip.
        for pair in [
            "a2a3 a7a6", "b2b3 b7b6", "c2c3 c7c6", "d2d3 d7d6",
            "e2e3 e7e6", "h2h3 h7h6", "a3a4 a6a5", "b3b4 b6b5",
        ] {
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
        guard
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero,
                modifierFlags: [.numericPad], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: arrow,
                charactersIgnoringModifiers: arrow, isARepeat: false, keyCode: 123)
        else {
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
