import ChessCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// A snapshot of the pieces in transit. Captures, including en passant, disappear
/// with the committed position. Promotion reveals the new piece on arrival.
struct BoardMotion: Identifiable {
    struct Leg: Equatable {
        let from: Int
        let to: Int
        let piece: Piece
    }

    static let duration = 0.18
    let id = UUID()
    let legs: [Leg]

    /// Only play a fresh commit. A drag, initial scene load, or redraw can
    /// already have presented this move at its destination.
    func playback(reduceMotion: Bool, alreadyShown: UUID?) -> BoardMotion? {
        reduceMotion || id == alreadyShown ? nil : self
    }

    init?(move: Move, before: Position) {
        guard let piece = before.board[move.from] else { return nil }
        var moves = [Leg(from: move.from, to: move.to, piece: piece)]
        if piece.kind == .king, abs(move.to - move.from) == 2 {
            let kingSide = move.to > move.from
            let from = move.from + (kingSide ? 3 : -4)
            let to = move.from + (kingSide ? 1 : -1)
            moves.append(Leg(from: from, to: to, piece: Piece(.rook, piece.color)))
        }
        legs = moves
    }
}

struct BoardAnnotationGesture {
    let from: Int
    private var leftOrigin = false

    let premoveClick: Bool

    init(from: Int, premoveClick: Bool = false) {
        self.from = from
        self.premoveClick = premoveClick
    }

    mutating func drag(to square: Int?) -> BoardAnnotationArrow? {
        if square != from { leftOrigin = true }
        guard !premoveClick, let square, square != from else { return nil }
        return BoardAnnotationArrow(from: from, to: square)
    }

    @MainActor
    func finish(at square: Int?, on model: GameModel) {
        guard let square, BoardAnnotationTarget.isEnabled(on: model) else { return }
        if premoveClick {
            // Never fall through to a live move if the engine has replied.
            if !leftOrigin && square == from && model.canQueuePremove { model.tap(square) }
            return
        }
        if square != from {
            // Different down/up hits alone do not establish a drag.
            guard leftOrigin else { return }
            model.addAnnotationArrow(from: from, to: square)
        } else if !leftOrigin, model.premove != nil {
            model.cancelPremove()
        } else if !leftOrigin {
            model.toggleAnnotationSquare(square)
        }
    }

    static func square(at point: CGPoint, size: CGSize, whiteAtBottom: Bool) -> Int? {
        guard point.x >= 0, point.x < size.width, point.y >= 0, point.y < size.height else { return nil }
        return BoardCoordinates.square(
            row: Int(point.y * 8 / size.height), column: Int(point.x * 8 / size.width),
            whiteAtBottom: whiteAtBottom)
    }
}

#if os(macOS)
/// Annotation commands that need no square, shared by every way to reach them.
enum AnnotationCommand: CaseIterable {
    case undo, clearArrows, clearHighlights, clearMarks

    var title: String {
        switch self {
        case .undo: return "Undo Annotation"
        case .clearArrows: return "Clear Arrows"
        case .clearHighlights: return "Clear Highlights"
        case .clearMarks: return "Clear Arrows and Highlights"
        }
    }

    /// The key to press while the board is focused.
    var key: String {
        switch self {
        case .undo: return "u"
        case .clearArrows: return "A"
        case .clearHighlights: return "H"
        case .clearMarks: return "c"
        }
    }

    var keyHint: String {
        key == key.lowercased() ? key.uppercased() : "Shift-\(key)"
    }

    @MainActor
    func isAvailable(on model: GameModel) -> Bool {
        guard BoardAnnotationTarget.isEnabled(on: model) else { return false }
        switch self {
        case .undo: return model.canUndoAnnotation
        case .clearArrows: return !model.annotationArrows.isEmpty
        case .clearHighlights: return !model.annotationSquares.isEmpty
        case .clearMarks: return !model.annotationArrows.isEmpty || !model.annotationSquares.isEmpty
        }
    }

    @MainActor
    func perform(on model: GameModel) {
        guard isAvailable(on: model) else { return }
        switch self {
        case .undo: model.undoAnnotation()
        case .clearArrows: model.clearAnnotationArrows()
        case .clearHighlights: model.clearAnnotationSquares()
        case .clearMarks: model.clearPositionAnnotations()
        }
    }
}

/// One entry in the board's Control-click menu, the Annotate menu and the VoiceOver actions.
struct BoardMenuAction: Identifiable {
    let title: String
    var isEnabled = true
    let perform: @MainActor () -> Void
    var id: String { title }

    @MainActor
    static func menu(_ groups: [[BoardMenuAction]]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for action in group { menu.addItem(Item(action)) }
        }
        return menu
    }

    private final class Item: NSMenuItem {
        private let perform: @MainActor () -> Void

        init(_ action: BoardMenuAction) {
            perform = action.perform
            super.init(title: action.title, action: #selector(choose), keyEquivalent: "")
            target = self
            isEnabled = action.isEnabled
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        @MainActor @objc private func choose() { perform() }
    }
}

/// The scene and flat boards share one secondary-button path. A background view
/// locates the flat board without intercepting primary clicks, drags or scrolling.
struct FlatAnnotationInput: NSViewRepresentable {
    let target: BoardAnnotationTarget?

    func makeCoordinator() -> BoardMouseInput { BoardMouseInput() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let input = context.coordinator
        guard let target else {
            if input.target != nil { input.detach() }
            return
        }
        if input.target == nil {
            input.attach(to: view) { point, view, whiteAtBottom in
                let local = CGPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
                return BoardAnnotationGesture.square(at: local, size: view.bounds.size, whiteAtBottom: whiteAtBottom)
            }
        }
        input.target = target
    }

    static func dismantleNSView(_ view: NSView, coordinator: BoardMouseInput) { coordinator.detach() }
}

@MainActor
final class BoardMouseInput: NSObject {
    var target: BoardAnnotationTarget? {
        didSet {
            if target == nil || origin?.isCurrent == false {
                gesture = nil
                origin = nil
            }
        }
    }
    private var gesture: BoardAnnotationGesture?
    private var origin: BoardAnnotationTarget?
    private var monitor: Any?

    func attach(to view: NSView, square: @escaping (CGPoint, NSView, Bool) -> Int?) {
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowResigned(_:)),
            name: NSWindow.didResignKeyNotification, object: nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .rightMouseDown, .rightMouseDragged, .rightMouseUp, .keyDown,
        ]) {
            [weak self, weak view] event in
            guard let self, let view, let window = view.window, event.window === window,
                !view.isHiddenOrHasHiddenAncestor, window.attachedSheet == nil,
                let target = self.target
            else {
                self?.cancel()
                return event
            }
            if event.type == .keyDown {
                guard event.keyCode == 53, self.gesture != nil else { return event }
                self.escape()
                return nil
            }
            let point = view.convert(event.locationInWindow, from: nil)
            let hit = view.visibleRect.contains(point) ? square(point, view, target.context.whiteAtBottom) : nil
            if event.type == .leftMouseDown {
                guard let menu = self.menu(at: hit, control: event.modifierFlags.contains(.control)) else {
                    return event
                }
                NSMenu.popUpContextMenu(menu, with: event, for: view)
                return nil
            }
            return self.handle(event.type, at: hit, shift: event.modifierFlags.contains(.shift)) ? nil : event
        }
    }

    /// Control-click opens the board menu. Ordinary clicks and the secondary button are unaffected.
    func menu(at hit: Int?, control: Bool) -> NSMenu? {
        guard control, gesture == nil, let hit, let target, target.isCurrent else { return nil }
        return target.guardedActions(at: hit).map(BoardMenuAction.menu)
    }

    /// Consume only gestures that started on this board.
    func handle(_ type: NSEvent.EventType, at hit: Int?, shift: Bool = false) -> Bool {
        guard let target, target.isCurrent, origin?.isCurrent != false else {
            cancel()
            return false
        }
        switch type {
        case .rightMouseDown:
            cancel()
            guard let hit else { return false }
            origin = target
            gesture = BoardAnnotationGesture(from: hit, premoveClick: shift)
        case .rightMouseDragged:
            guard gesture != nil else { return false }
            target.preview(gesture?.drag(to: hit))
        case .rightMouseUp:
            guard let gesture else { return false }
            cancel()
            gesture.finish(at: hit, on: target.model)
        default:
            return false
        }
        return true
    }

    @objc private func windowResigned(_ notification: Notification) { cancel() }

    func escape() {
        // Only discard an unfinished premove. Cancelling an arrow must
        // preserve any premove that was already queued.
        if gesture?.premoveClick == true, let origin, origin.isCurrent,
            origin.model.canQueuePremove, origin.model.premove == nil
        {
            origin.model.cancelPremove()
        }
        cancel()
    }

    func cancel() {
        guard gesture != nil else { return }
        gesture = nil
        origin = nil
        target?.preview(nil)
    }

    func detach() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
        gesture = nil
        origin = nil
        target = nil
    }
}
#endif

/// Bind an in-progress annotation to the displayed position and orientation.
@MainActor
struct BoardAnnotationTarget {
    struct Context: Equatable {
        let game: Int
        let ply: Int
        let review: Int?
        let whiteAtBottom: Bool

        @MainActor
        init(_ model: GameModel) {
            game = model.gameID
            ply = model.record.moves.count
            review = model.reviewPly
            whiteAtBottom = model.whiteAtBottom
        }
    }

    let model: GameModel
    let context: Context
    let preview: (BoardAnnotationArrow?) -> Void
    #if os(macOS)
    var actions: (Int) -> [[BoardMenuAction]]? = { _ in nil }

    // AppKit can keep a menu open while the engine replies. Check the original
    // target at invocation for Control-click, the menu bar and VoiceOver alike.
    func guardedActions(at square: Int) -> [[BoardMenuAction]]? {
        actions(square)?.map { group in
            group.map { action in
                BoardMenuAction(title: action.title, isEnabled: action.isEnabled) {
                    guard self.isCurrent else { return }
                    action.perform()
                }
            }
        }
    }
    #endif

    init(model: GameModel, preview: @escaping (BoardAnnotationArrow?) -> Void) {
        self.model = model
        context = Context(model)
        self.preview = preview
    }

    static func isEnabled(on model: GameModel) -> Bool {
        model.promotionChoices == nil && model.pendingMove == nil
    }

    var isCurrent: Bool {
        context == Context(model) && Self.isEnabled(on: model)
    }
}

/// Separate from the accessible squares, which always expose the committed board.
struct MovingPieces: View {
    let motion: BoardMotion
    let cell: CGFloat
    let style: PieceStyle
    let center: (Int) -> CGPoint
    let completion: () -> Void
    @State private var arrived = false

    var body: some View {
        ZStack {
            ForEach(motion.legs, id: \.to) { leg in
                PieceView(piece: leg.piece, style: style, size: cell)
                    .frame(width: cell, height: cell)
                    .position(center(arrived ? leg.to : leg.from))
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: BoardMotion.duration)) {
                arrived = true
            } completion: {
                completion()
            }
        }
    }
}
