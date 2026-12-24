#if os(macOS) && DEBUG
import AppKit
import ChessCore

/// Menu validation and dispatch can each span multiple AppKit run-loop turns.
/// Yield to the main actor while waiting. Never resend a shortcut on timeout.
@MainActor
func waitForTakebackState(timeout: Duration = .seconds(2), _ ready: @MainActor () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !ready() {
        guard ContinuousClock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// Exercise SwiftUI's actual menu routing on the disposable CI desktop. The
/// reasoning sample starts with the computer playing White and Black to move.
@MainActor
func verifyTakebackShortcuts(_ model: GameModel) async throws {
    guard let gameWindow = NSApp.mainWindow else { fatalError("Missing game window") }
    gameWindow.makeKeyAndOrderFront(nil)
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
        let title = redo ? "Redo Move" : "Undo Move"
        let enabled = try await waitForTakebackState {
            guard NSApp.keyWindow === gameWindow, let menu = NSApp.mainMenu else { return false }
            menu.update()
            guard let edit = menu.item(withTitle: "Edit")?.submenu else { return false }
            edit.update()
            guard let item = edit.item(withTitle: title) else { return false }
            return item.isEnabled && item.target is MoveMenuTarget
        }
        guard enabled, let window = NSApp.keyWindow, let menu = NSApp.mainMenu else {
            let edit = NSApp.mainMenu?.item(withTitle: "Edit")?.submenu
            let items = edit?.items.prefix(2).map { "\($0.title)=\($0.isEnabled)" } ?? []
            fatalError(
                "\(title) unavailable: gameKey=\(gameWindow.isKeyWindow), items=\(items), "
                    + "canUndo=\(model.canUndo), canRedo=\(model.canRedo)")
        }
        let start = ContinuousClock.now
        let key = redo ? "Z" : "z"
        @MainActor func keyEvent(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(
                with: type, location: .zero,
                modifierFlags: redo ? [.command, .shift] : [.command],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "z", charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: 6)
        }
        guard let event = keyEvent(.keyDown), let release = keyEvent(.keyUp),
            menu.performKeyEquivalent(with: event)
        else {
            let item = menu.item(withTitle: "Edit")?.submenu?.item(withTitle: title)
            fatalError(
                "Edit did not handle \(title), key=\(item?.keyEquivalent ?? "-"), "
                    + "flags=\(item?.keyEquivalentModifierMask.rawValue ?? 0), enabled=\(item?.isEnabled == true)")
        }
        window.sendEvent(release)
        let expected = redo ? after : before
        let restored = try await waitForTakebackState {
            model.position.fen == expected && model.isHumanTurn && model.record.moves.count == (redo ? 3 : 1)
                && model.canRedo == !redo
        }
        guard restored else {
            fatalError(
                "\(title) expected \(expected), got \(model.position.fen), "
                    + "humanTurn=\(model.isHumanTurn), moves=\(model.record.moves.count), canRedo=\(model.canRedo)")
        }
        // The capture runner terminates the app after the screenshot. Write
        // synchronously so both shortcut results survive in the CI log.
        let shortcut = redo ? "Shift-Cmd-Z" : "Cmd-Z"
        let message =
            "\(shortcut) restored Black’s turn at ply \(model.record.moves.count) in \(start.duration(to: .now))\n"
        FileHandle.standardError.write(Data(message.utf8))
        // Finish the first menu highlight before pressing the same physical
        // key with different modifiers. Neither action is retried.
        if !redo { try await Task.sleep(for: .milliseconds(350)) }
    }
}
#endif
