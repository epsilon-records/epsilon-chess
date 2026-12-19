import ChessCore
#if os(macOS)
import AppKit
#endif
import SwiftUI

/// Both clocks at the start of a turn.
struct ClockReading: Codable, Equatable, Sendable {
    let white: Double
    let black: Double

    init(_ seconds: [PieceColor: Double]) {
        white = max(0, seconds[.white] ?? 0)
        black = max(0, seconds[.black] ?? 0)
    }

    var seconds: [PieceColor: Double] { [.white: white, .black: black] }
}

/// What Undo needs to restore the clocks, and what Redo needs to restore the game.
struct TakebackHistory {
    /// The game as it stood when the player chose Undo.
    struct Point {
        let record: GameRecord
        let remaining: [PieceColor: Double]
        let clocks: [Int: ClockReading]
        let flaggedColor: PieceColor?
        let choice: RecordedChoice?
        let headers: [String: String]
    }

    /// Clock readings by the number of moves already played.
    var clocks: [Int: ClockReading] = [:]
    /// Undone games, the next one to redo last.
    var undone: [Point] = []

    /// Games saved by older versions have no early readings. Use the first known one.
    func reading(at ply: Int) -> ClockReading? {
        clocks.filter { $0.key >= ply }.min { $0.key < $1.key }?.value
    }

    /// The move count after one Undo. Against the computer this is always the player's
    /// own turn. Pass nil for a two-player game, where Undo removes a single move.
    static func target(in record: GameRecord, human: PieceColor?) -> Int? {
        let replied = human != nil && record.current.sideToMove == human
        let ply = record.moves.count - (replied ? 2 : 1)
        return ply >= 0 ? ply : nil
    }
}

#if os(macOS)
/// Edit > Undo and Redo. Text being edited keeps its own history. Otherwise both act on
/// moves, never on board annotations, which have their own undo key.
enum MoveHistoryCommand: CaseIterable {
    case undo, redo

    var shortcut: GameShortcut { self == .undo ? .undo : .redo }

    func title(editingText: Bool) -> String {
        (self == .undo ? "Undo" : "Redo") + (editingText ? "" : " Move")
    }

    @MainActor
    func isAvailable(on model: GameModel?) -> Bool {
        (self == .undo ? model?.canUndo : model?.canRedo) ?? false
    }

    @MainActor
    func perform(on model: GameModel?) {
        perform(on: model, responder: NSApp?.keyWindow?.firstResponder)
    }

    @MainActor
    func perform(on model: GameModel?, responder: NSResponder?) {
        if let editor = responder as? NSTextView {
            editor.tryToPerform(Selector((self == .undo ? "undo:" : "redo:")), with: nil)
        } else if self == .undo {
            model?.undo()
        } else {
            model?.redo()
        }
    }
}

/// Whether a text field or editor has changes, so its Undo stays enabled in any window.
@MainActor
@Observable
final class TextEditing {
    static let shared = TextEditing()
    private(set) var isActive = false

    private init() {
        for (name, active) in [(NSText.didBeginEditingNotification, true), (NSText.didEndEditingNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isActive = active }
            }
        }
    }
}

struct MoveHistoryButtons: View {
    let model: GameModel?
    private let text = TextEditing.shared

    init(model: GameModel?) { self.model = model }

    var body: some View {
        ForEach(MoveHistoryCommand.allCases, id: \.self) { command in
            Button(command.title(editingText: text.isActive)) { command.perform(on: model) }
                .keyboardShortcut(command.shortcut.keys)
                .disabled(!text.isActive && !command.isAvailable(on: model))
        }
    }
}
#endif
