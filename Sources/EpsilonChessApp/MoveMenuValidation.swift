#if os(macOS)
import AppKit
import SwiftUI

/// SwiftUI declares the Edit commands and key equivalents. AppKit can validate
/// them between scene updates, so give the two game items a live window target.
struct MoveMenuValidation: NSViewRepresentable {
    let game: GameContext?

    func makeNSView(context: Context) -> MoveMenuTarget { MoveMenuTarget() }

    func updateNSView(_ view: MoveMenuTarget, context: Context) {
        view.model = game?.model
        view.scheduleUpdate()
    }
}

@MainActor
final class MoveMenuTarget: NSView, NSMenuItemValidation {
    weak var model: GameModel?
    private var scheduled = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard window != nil else { return }
        // SwiftUI can rebuild Edit when a window or text field gains focus.
        for name in [
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
            NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification,
            NSText.didEndEditingNotification,
        ] {
            center.addObserver(self, selector: #selector(menuChanged(_:)), name: name, object: nil)
        }
        scheduleUpdate()
    }

    @objc private func menuChanged(_ notification: Notification) {
        scheduleUpdate()
    }

    func scheduleUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            guard self.window != nil, let menu = NSApp.mainMenu else { return }
            for item in menu.items {
                if let submenu = item.submenu, submenu.item(withTitle: "Undo Move") != nil {
                    self.bind(submenu)
                    break
                }
            }
        }
    }

    func bind(_ menu: NSMenu) {
        for command in [MoveHistoryCommand.undo, .redo] {
            guard let item = menu.item(withTitle: command.title(editingText: false)),
                item.keyEquivalent.lowercased() == "z"
            else { continue }
            let action = command == .undo ? #selector(undoMove(_:)) : #selector(redoMove(_:))
            // AppKit matches charactersIgnoringModifiers, which retains Shift.
            // A lowercase "z" on both items can route Shift-Cmd-Z to Undo.
            if command == .redo {
                if item.keyEquivalent != "Z" { item.keyEquivalent = "Z" }
                if item.keyEquivalentModifierMask != [.command, .shift] {
                    item.keyEquivalentModifierMask = [.command, .shift]
                }
            }
            if item.target !== self { item.target = self }
            if item.action != action { item.action = action }
            // SwiftUI menus may have automatic item validation turned off.
            let enabled = validateMenuItem(item)
            if item.isEnabled != enabled { item.isEnabled = enabled }
        }
    }

    private var activeModel: GameModel? {
        guard let window, window.isKeyWindow, window.attachedSheet == nil else { return nil }
        return model
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if NSApp.keyWindow?.firstResponder is NSTextView { return true }
        if item.action == #selector(undoMove(_:)) { return activeModel?.canUndo == true }
        if item.action == #selector(redoMove(_:)) { return activeModel?.canRedo == true }
        return false
    }

    @objc private func undoMove(_ sender: NSMenuItem) {
        MoveHistoryCommand.undo.perform(on: activeModel)
    }

    @objc private func redoMove(_ sender: NSMenuItem) {
        MoveHistoryCommand.redo.perform(on: activeModel)
    }
}
#endif
