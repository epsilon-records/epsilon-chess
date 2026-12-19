#if os(macOS) && DEBUG
import AppKit
import ChessCore

/// Exercise SwiftUI's actual menu routing on the disposable CI desktop. The
/// reasoning sample starts with the computer playing White and Black to move.
@MainActor
func verifyTakebackShortcuts(_ model: GameModel) async throws {
    let before = model.position.fen
    guard let move = model.position.legalMoves().first(where: { $0.uci == "e7e5" }) else {
        fatalError("Expected Black's first turn")
    }
    model.play(move)
    let deadline = ContinuousClock.now + .seconds(10)
    while model.isThinking && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(100))
    }
    guard model.record.moves.count == 3, model.isHumanTurn else {
        fatalError("Expected a reply to Black's move")
    }
    let after = model.position.fen
    for redo in [false, true] {
        // Allow the focused scene and command enablement to follow the move.
        try await Task.sleep(for: .milliseconds(300))
        guard let window = NSApp.keyWindow, let menu = NSApp.mainMenu,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                  modifierFlags: redo ? [.command, .shift] : [.command],
                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                  context: nil, characters: redo ? "Z" : "z",
                  charactersIgnoringModifiers: redo ? "Z" : "z", isARepeat: false, keyCode: 6),
              menu.performKeyEquivalent(with: event) else {
            fatalError("The Edit menu did not handle \(redo ? "Redo" : "Undo")")
        }
        try await Task.sleep(for: .milliseconds(100))
        guard model.position.fen == (redo ? after : before), model.isHumanTurn else {
            fatalError("The shortcut did not restore Black's expected turn")
        }
    }
}
#endif
