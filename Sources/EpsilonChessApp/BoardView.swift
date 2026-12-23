import ChessCore
import SwiftUI

struct BoardOverlayState {
    let badgeSquare: Int?
    let badge: MoveQuality?
    let selectedSquare: Int?
    let keyboardSquare: Int?
    let legalTargets: Set<Int>
    let showLegalMoves: Bool
    let lastMoveSquares: Set<Int>
    let checkedKing: Int?
    let checkmateKing: Int?
    let hintSquares: Set<Int>
    let arrows: [(from: Int, to: Int)]
    let annotationSquares: Set<Int>
    let annotationTarget: BoardAnnotationTarget?
    let motion: BoardMotion?
    let reduceMotion: Bool
    var premoves: [Move] = []
}

extension Move {
    func premoveDescription(at square: Int) -> String {
        if square == from { return ", Premove queued to " + Sq.name(to) }
        if square == to { return ", Premove destination from " + Sq.name(from) }
        return ""
    }
}

/// One activation path for pointer, keyboard and accessibility actions.
enum BoardTool: Equatable {
    case move, highlight, arrow(from: Int?)

    var drawsArrows: Bool {
        if case .arrow = self { return true }
        return false
    }

    var arrowStart: Int? {
        if case let .arrow(from) = self { return from }
        return nil
    }

    @MainActor
    mutating func activate(_ square: Int, on model: GameModel) {
        switch self {
        case .move:
            model.tap(square)
        case .highlight:
            model.toggleAnnotationSquare(square)
        case .arrow(nil):
            self = .arrow(from: square)
        case .arrow(let from?):
            if from == square {
                model.removeAnnotationArrows(from: square)
            } else {
                model.addAnnotationArrow(from: from, to: square)
            }
            self = .arrow(from: nil)
        }
    }
}

/// A dark edge for light tiles and a white inner edge for dark tiles.
/// Keep the perimeter free for the keyboard cursor.
struct AnnotationHighlight: View {
    let cell: CGFloat

    var body: some View {
        ZStack {
            Rectangle().fill(Color.purple.opacity(0.32))
            Circle().strokeBorder(Color(red: 0.19, green: 0.04, blue: 0.32), lineWidth: cell * 0.07)
                .padding(cell * 0.08)
            Circle().strokeBorder(.white, lineWidth: cell * 0.045)
                .padding(cell * 0.15)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct BoardClip: ViewModifier {
    let shared: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if shared { content } else { content.clipShape(RoundedRectangle(cornerRadius: 3)) }
    }
}

struct BoardView: View {
    #if os(macOS)
    static let toolbarHeight: CGFloat = 28
    #else
    static let toolbarHeight: CGFloat = 40
    #endif
    let model: GameModel
    var showsAnnotationControls = true
    private let gridInset: CGFloat
    @State private var boardWidth: CGFloat?

    /// The square a piece is being dragged from, and where the pointer is now (board coordinates).
    @State private var dragFrom: Int?
    @State private var dragPoint: CGPoint = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moving: BoardMotion?
    @State private var droppedMove: UUID?
    @State private var preview: BoardAnnotationArrow?
    @State private var tool = BoardTool.move
    @Binding private var showingNoteEditor: Bool

    init(
        model: GameModel, showsAnnotationControls: Bool = true, gridInset: CGFloat = 2,
        showingNoteEditor: Binding<Bool> = .constant(false)
    ) {
        self.model = model
        self.showsAnnotationControls = showsAnnotationControls
        self.gridInset = gridInset
        _showingNoteEditor = showingNoteEditor
    }
    @State private var noteDraft = ""
    @State private var projection = BoardProjection()
    @State private var keyboardSquare = 0
    @AccessibilityFocusState private var spokenSquare: Int?
    @FocusState private var boardFocused: Bool

    private let settings = AppSettings.shared
    private var light: Color { settings.boardTheme.light }
    private var dark: Color { settings.boardTheme.dark }
    private var displayArrows: [(from: Int, to: Int)] {
        var arrows = model.annotationArrows
        if let preview, !arrows.contains(preview) { arrows.append(preview) }
        return arrows.map { (from: $0.from, to: $0.to) }
    }

    private var annotationTarget: BoardAnnotationTarget? {
        guard showsAnnotationControls, BoardAnnotationTarget.isEnabled(on: model), dragFrom == nil else { return nil }
        var target = BoardAnnotationTarget(model: model) { preview = $0 }
        #if os(macOS)
        target.actions = menuActions
        #endif
        return target
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                #if os(macOS)
                if !showsAnnotationControls {
                    Text("Inspect with arrows · [ ] to seek")
                        .font(.caption).foregroundStyle(.secondary)
                        .layoutPriority(-1)
                }
                if showsAnnotationToolbar {
                    AnnotationToolbar(model: model, perform: annotateFromToolbar, editNote: editNote)
                        .layoutPriority(1)
                    if tool.arrowStart != nil {
                        Text(markupHint).font(.caption).foregroundStyle(.secondary)
                    }
                } else if let start = tool.arrowStart {
                    Text("Arrow from \(Sq.name(start))").font(.caption).foregroundStyle(.secondary)
                } else if annotationTarget != nil && !model.position.isCheckmate && !model.isReviewing {
                    Spacer(minLength: 0)
                    Text(markupHint)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .minimumScaleFactor(0.75)
                        .help(
                            "Control-click for board actions. Right-click to highlight or right-drag for arrows. Shift-right-click two squares to premove. A: arrow, H: highlight, N: note, U: undo annotation. Shift-A: clear arrows, Shift-H: clear highlights, C: clear both. Notes are kept."
                        )
                }
                #else
                if showsAnnotationControls { annotationControls }
                #endif
                Spacer(minLength: 0)
                // Status changes must never consume any of the board's square.
                if model.position.isCheckmate {
                    Text("CHECKMATE")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Color.red, in: Capsule())
                        .accessibilityLabel("Checkmate")
                }
                if boardFocused && settings.boardPerspective != .flat {
                    Label(Sq.name(keyboardSquare), systemImage: "keyboard")
                        .font(.caption.weight(.semibold))
                        .accessibilityLabel("Keyboard square: \(Sq.name(keyboardSquare))")
                }
                if let ply = model.reviewPly {
                    let progress = "\(ply)/\(model.record.moves.count)"
                    ViewThatFits(in: .horizontal) {
                        Label("Historical position · \(progress)", systemImage: "clock.arrow.circlepath")
                            .fixedSize()
                        Text(progress)
                    }
                    .font(.caption.bold())
                    .minimumScaleFactor(0.7)
                    .padding(5)
                    .background(Color.orange.opacity(0.2), in: Capsule())
                    .help(HistoryRows.plyDefinition)
                    .accessibilityLabel(HistoryRows.progressLabel(ply: ply, count: model.record.moves.count))
                }
            }
            .lineLimit(1)
            .frame(height: Self.toolbarHeight)
            .frame(width: boardWidth, alignment: .leading)

            interactiveBoard
        }
    }

    private var interactiveBoard: some View {
        animatedBoard
            // Entering final-ply review can leave the position itself unchanged.
            .onChange(of: annotationTarget?.context) { _, _ in
                preview = nil
                #if os(macOS)
                tool = .move
                #endif
            }
            .onChange(of: settings.boardPerspective) { _, _ in
                moving = nil
                preview = nil
            }
    }

    private var animatedBoard: some View {
        boardGrid
            .onChange(of: model.boardMotion?.id) { _, _ in
                guard settings.boardPerspective == .flat else { return }
                moving = model.boardMotion?.playback(reduceMotion: reduceMotion, alreadyShown: droppedMove)
            }
            .onChange(of: model.whiteAtBottom) { _, _ in moving = nil }
            .onChange(of: reduceMotion) { _, _ in moving = nil }
            .onChange(of: dragFrom) { _, source in
                if source != nil { moving = nil }
            }
    }

    @ViewBuilder private var boardGrid: some View {
        #if os(macOS)
        if showsAnnotationControls {
            playableBoard
        } else {
            reviewDiagram
        }
        #else
        playableBoard
        #endif
    }

    #if os(macOS)
    private func seek(_ delta: Int) {
        let focus = spokenSquare
        guard ReviewNavigation.seek(delta, on: model) else { return }
        if let focus {
            Task { @MainActor in
                await Task.yield()
                guard keyboardSquare == focus else { return }
                spokenSquare = focus
            }
        }
    }

    private var reviewDiagram: some View {
        let ply = model.reviewPly ?? model.record.moves.count
        let marks = Marks(position: model.position, targets: [])
        return
            artwork
            .allowsHitTesting(false)
            .overlay {
                Color.clear.contentShape(Rectangle()).onTapGesture { boardFocused = true }
            }
            .accessibilityRepresentation {
                VStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<8, id: \.self) { column in
                                let s = square(row: row, column: column)
                                Color.clear
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(squareLabel(s))
                                    .accessibilityAddTraits(.isStaticText)
                                    .accessibilityFocused($spokenSquare, equals: s)
                                    .accessibilityValue(marks.checkAccessibilityValue(at: s) ?? "")
                                    .accessibilitySortPriority(Double(64 - row * 8 - column))
                                    .accessibilityAction(named: "Previous ply") { seek(-1) }
                                    .accessibilityAction(named: "Next ply") { seek(1) }
                            }
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(
                    "Read-only chess board, ply \(ply) of \(model.record.moves.count), \(model.whiteAtBottom ? "white" : "black") at bottom"
                )
            }
            .focusable()
            .focusEffectDisabled()
            .focused($boardFocused)
            .onChange(of: spokenSquare) { _, square in
                if let square { keyboardSquare = square }
            }
            .onKeyPress { press in
                // Some layouts produce brackets with Option (e.g. German Option-5/6).
                if press.modifiers.isDisjoint(with: [.command, .control]),
                    press.characters == "[" || press.characters == "]"
                {
                    seek(press.characters == "[" ? -1 : 1)
                    return .handled
                }
                // Arrow events also carry numeric-pad and function flags.
                guard press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return .ignored }
                if let next = ReviewNavigation.destination(
                    press.key, from: keyboardSquare, whiteBelow: model.whiteAtBottom)
                {
                    keyboardSquare = next
                    spokenSquare = next
                } else if press.key != .return && press.key != .space {
                    return .ignored
                }
                return .handled
            }
            .padding(2)
    }
    #endif

    @Environment(\.colorScheme) private var boardScheme
    @Environment(\.displayScale) private var displayScale

    private var sharedLiveBoard: Bool {
        #if os(macOS)
        ProcessInfo.processInfo.environment["EPSILON_SHARED_BOARD"] == "1" && settings.pieceStyle == .classic
            && !settings.usesInk && !model.isReviewing
        #else
        false
        #endif
    }

    #if os(macOS)
    private var annotationInput: some View {
        FlatAnnotationInput(target: annotationTarget)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
    #endif

    private func sharedImage(size: CGFloat, marks: Marks) -> CGImage? {
        #if os(macOS)
        guard ProcessInfo.processInfo.environment["EPSILON_SHARED_BOARD"] == "1",
            settings.pieceStyle == .classic, !settings.usesInk,
            dragFrom == nil, moving == nil,
            model.annotationSquares.isEmpty, model.hint == nil, marks.checkmateKing == nil
        else { return nil }
        func rgb(_ color: Color) -> UInt32? {
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
            func byte(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * 255).rounded()) }
            return byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
        }
        guard let lightRGB = rgb(light), let darkRGB = rgb(dark) else { return nil }
        let last = model.lastMove.map { [$0.from, $0.to] } ?? []
        return SharedBoard.image(
            fen: model.position.fen, size: Int((size * displayScale).rounded()),
            flipped: !model.whiteAtBottom, coordinates: settings.showCoordinates,
            light: lightRGB, dark: darkRGB, selected: model.selected,
            legal: settings.showLegalMoves ? marks.targets : [],
            last: settings.highlightLastMove ? last : [], check: marks.checkedKing,
            classicScale: model.isReviewing ? 0 : displayScale, darkMode: boardScheme == .dark)
        #else
        return nil
        #endif
    }

    private var artwork: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let cell = size / 8
            let marks = Marks(position: model.position, targets: model.legalTargets)
            let raster = settings.boardPerspective == .flat ? sharedImage(size: size, marks: marks) : nil
            Group {
                if settings.boardPerspective == .flat {
                    VStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { row in
                            HStack(spacing: 0) {
                                ForEach(0..<8, id: \.self) { column in
                                    squareView(
                                        square(row: row, column: column), row: row, column: column, cell: cell,
                                        marks: marks, shared: raster != nil)
                                }
                            }
                        }
                    }
                    .frame(width: size, height: size)
                    .background {
                        if let raster {
                            Image(decorative: raster, scale: displayScale)
                                .resizable().interpolation(.none).allowsHitTesting(false)
                        }
                    }
                    #if os(macOS)
                    // Review and the native fallback composite the AppKit view
                    // behind opaque squares before antialiasing the outer edge.
                    .background { if !sharedLiveBoard { annotationInput } }
                    .compositingGroup()
                    #endif
                    .overlay { movingPieces(cell: cell) }
                    .overlay(alignment: .topLeading) { dragOverlay(cell: cell) }
                    .overlay { arrowOverlay(size: size) }
                    .modifier(BoardClip(shared: raster != nil && !model.isReviewing))
                    #if os(macOS)
                    // Keep the AppKit event monitor alive across artwork changes,
                    // including a mid-drag transition to the fallback.
                    .background { if sharedLiveBoard { annotationInput } }
                    #endif
                    .coordinateSpace(name: "board")
                    .gesture(dragGesture(cell: cell))
                } else {
                    SceneKitBoardView(
                        projection: projection,
                        spokenSquare: $spokenSquare,
                        pieces: model.position.board,
                        whiteAtBottom: model.whiteAtBottom,
                        theme: settings.boardTheme,
                        perspective: settings.boardPerspective,
                        overlays: BoardOverlayState(
                            badgeSquare: model.lastMove?.to, badge: model.displayedQuality,
                            selectedSquare: model.selected, keyboardSquare: boardFocused ? keyboardSquare : nil,
                            legalTargets: marks.targets, showLegalMoves: settings.showLegalMoves,
                            lastMoveSquares: settings.highlightLastMove
                                ? Set([model.lastMove?.from, model.lastMove?.to].compactMap { $0 }) : [],
                            checkedKing: marks.checkedKing, checkmateKing: marks.checkmateKing,
                            hintSquares: model.hint.map { Set([$0.move.from, $0.move.to]) } ?? [],
                            arrows: displayArrows, annotationSquares: model.annotationSquares,
                            annotationTarget: annotationTarget, motion: model.boardMotion, reduceMotion: reduceMotion,
                            premoves: model.premoves
                        ),
                        onSquareTap: activateSquare,
                        onBeginDrag: { square in
                            guard showsAnnotationControls, tool == .move else { return false }
                            boardFocused = true
                            keyboardSquare = square
                            return model.beginDrag(square)
                        },
                        onDrop: { from, to in
                            guard showsAnnotationControls else { return }
                            model.drop(from: from, to: to)
                        }
                    )
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
            }
            .task(id: settings.liveQuality) { model.qualityPreferenceChanged() }
            .alert("Position note", isPresented: $showingNoteEditor) {
                TextField("Add a note", text: $noteDraft)
                Button("Save") { model.setAnnotationNote(noteDraft) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Notes are saved with this position on this device.")
            }
            .overlay {
                if raster == nil || model.isReviewing {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(
                            settings.usesInk
                                ? (model.isReviewing ? PlayInk.coral : PlayInk.black)
                                : (model.isReviewing ? Color.orange : Color.primary.opacity(0.16)),
                            lineWidth: model.isReviewing ? 4 : (settings.usesInk ? 3 : 1)
                        )
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if settings.boardPerspective == .flat {
                    qualityOverlay(cell: cell)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.displayedQuality)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            #if os(macOS)
            .overlay {
                if boardFocused {
                    // Draw inside the actual grid, even during live resize or a change of turn.
                    RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            #endif
            .background {
                if settings.usesInk {
                    RoundedRectangle(cornerRadius: 3).fill(Color.primary).offset(x: 3, y: 3)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .shadow(color: Color.black.opacity(settings.usesInk ? 0 : 0.10), radius: 3, x: 0, y: 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .onGeometryChange(for: CGFloat.self) {
            min($0.size.width, $0.size.height)
        } action: {
            boardWidth = $0
        }
    }

    private var playableBoard: some View {
        artwork
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                "Chess board, \(settings.boardPerspective.name) perspective\(model.isReviewing ? ", historical position" : ", live position")"
            )
            .accessibilityValue(settings.boardPerspective == .flat ? "" : destinationFeedback)
            .accessibilityHint(
                "Click the board to focus it. Use arrow keys to move the keyboard square, then Return or Space to use the current tool."
            )
            .focusable(model.promotionChoices == nil)
            #if os(macOS)
        .focusEffectDisabled()
            #endif
            .focused($boardFocused)
            .onKeyPress(.leftArrow) {
                moveKeyboardCursor(horizontal: -1, vertical: 0); return .handled
            }
            .onKeyPress(.rightArrow) {
                moveKeyboardCursor(horizontal: 1, vertical: 0); return .handled
            }
            .onKeyPress(.upArrow) {
                moveKeyboardCursor(horizontal: 0, vertical: 1); return .handled
            }
            .onKeyPress(.downArrow) {
                moveKeyboardCursor(horizontal: 0, vertical: -1); return .handled
            }
            .onKeyPress(.return) {
                activateSquare(keyboardSquare); return .handled
            }
            .onKeyPress(.space) {
                activateSquare(keyboardSquare); return .handled
            }
            #if os(macOS)
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.isDisjoint(with: [.command, .control, .option]), annotationTarget != nil else {
                return .ignored
            }
            // Caps Lock must not turn a mark into a clear, so read Shift itself.
            let letter = press.characters.lowercased()
            let key = press.modifiers.contains(.shift) ? letter.uppercased() : letter
            if let command = AnnotationCommand.allCases.first(where: { $0.key == key }) {
                annotate(command)
                return .handled
            }
            switch key {
            case "a": markArrow(at: keyboardSquare)
            case "h": markSquare(at: keyboardSquare)
            case "n": editNote()
            default: return .ignored
            }
            return .handled
        }
        .onChange(of: spokenSquare) { _, square in
            if let square { keyboardSquare = square }
        }
        .accessibilityActions {
            if let actions = annotationTarget?.guardedActions(at: spokenSquare ?? keyboardSquare) {
                ForEach(actions.joined().filter(\.isEnabled)) { action in
                    Button(action.title) { action.perform() }
                }
            }
        }
        .focusedSceneValue(\.boardActions, annotationTarget?.guardedActions(at: keyboardSquare))
        #endif
        .onKeyPress(.escape) {
            if tool != .move { tool = .move; return .handled }
            model.cancelPremove()
            model.cancelPendingMove()
            return .handled
        }
        .allowsHitTesting(model.promotionChoices == nil)
        .accessibilityHidden(model.promotionChoices != nil)
        .overlay {
            if let choice = model.promotionChoices,
                let square = BoardCoordinates.displayPosition(for: choice.to, whiteAtBottom: model.whiteAtBottom)
            {
                GeometryReader { geo in
                    let size = min(geo.size.width, geo.size.height)
                    let flat = settings.boardPerspective == .flat
                    // SCNView can finish layout or move its camera after SwiftUI's update.
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: flat)) { _ in
                        let anchor = flat ? nil : projection.center(square, size: size)
                        PromotionPicker(
                            model: model, choice: choice,
                            layout: PromotionLayout(square: square, size: size, projected: anchor)
                        )
                        .id(choice.id)
                    }
                }
            }
        }
        .onChange(of: model.promotionChoices?.to) { previous, current in
            if current != nil {
                spokenSquare = nil
            } else if let destination = previous {
                keyboardSquare = destination
                boardFocused = true
                spokenSquare = destination
            }
        }
        .padding(gridInset)
    }

    @ViewBuilder
    private func qualityOverlay(cell: CGFloat) -> some View {
        if let move = model.lastMove, let quality = model.displayedQuality {
            let point = center(of: move.to, cell: cell)
            let diameter = MoveQuality.diameter(cell: cell)
            let offset = (cell - diameter) / 2
            QualityBadge(label: quality.label, diameter: diameter)
                .position(x: point.x + offset, y: point.y - offset)
                .transition(.scale.combined(with: .opacity))
        }
    }

    private var destinationFeedback: String {
        guard let move = model.lastMove, let quality = model.displayedQuality else { return "" }
        return Sq.name(move.to) + ", " + quality.explanation
    }

    #if os(macOS)
    /// Stays after the last mark is cleared, so the clear can be undone.
    private var showsAnnotationToolbar: Bool {
        showsAnnotationControls
            && (!model.annotationArrows.isEmpty || !model.annotationSquares.isEmpty || model.canUndoAnnotation)
    }

    private var markupHint: String {
        if let from = tool.arrowStart { return "Arrow from \(Sq.name(from)) · A to finish · Esc to cancel" }
        if model.canQueuePremove { return "Shift-right-click two squares to premove · Right-drag for arrows" }
        return "Right-drag for arrows · Right-click to highlight · N for notes"
    }

    private func markArrow(at square: Int) {
        keyboardSquare = square
        if tool.arrowStart == nil { tool = .arrow(from: nil) }
        tool.activate(square, on: model)
        if tool.arrowStart == nil { tool = .move }
    }

    private func markSquare(at square: Int) {
        keyboardSquare = square
        tool = .move
        model.toggleAnnotationSquare(square)
    }

    private func editNote() {
        tool = .move
        noteDraft = model.annotationNote
        showingNoteEditor = true
    }

    private func annotate(_ command: AnnotationCommand) {
        tool = .move
        command.perform(on: model)
    }

    private func menuActions(at square: Int) -> [[BoardMenuAction]] {
        let name = Sq.name(square)
        let arrow: String
        switch tool.arrowStart {
        case nil: arrow = "Start Arrow at \(name)"
        case square?: arrow = "Remove Arrows from \(name)"
        case let start?:
            let drawn = model.annotationArrows.contains(BoardAnnotationArrow(from: start, to: square))
            arrow = "\(drawn ? "Remove" : "Draw") Arrow from \(Sq.name(start)) to \(name)"
        }
        return [
            [
                BoardMenuAction(
                    title: model.annotationSquares.contains(square)
                        ? "Remove Highlight from \(name)" : "Highlight \(name)"
                ) {
                    boardFocused = true
                    markSquare(at: square)
                },
                BoardMenuAction(title: arrow) {
                    boardFocused = true
                    markArrow(at: square)
                },
                BoardMenuAction(title: "Edit Position Note…", perform: editNote),
            ],
            AnnotationCommand.allCases.map { command in
                BoardMenuAction(title: command.title, isEnabled: command.isAvailable(on: model)) { annotate(command) }
            },
        ]
    }

    private func annotateFromToolbar(_ command: AnnotationCommand) {
        annotate(command)
        // The button just used may be disabled or gone, so return to the board.
        boardFocused = true
        if !showsAnnotationToolbar { spokenSquare = keyboardSquare }
    }
    #else
    private var annotationControls: some View {
        HStack(spacing: 5) {
            Toggle(
                "Highlight Squares", systemImage: "square.dashed",
                isOn: Binding(
                    get: { tool == .highlight },
                    set: { tool = $0 ? .highlight : .move }
                )
            )
            .help("Highlight squares, or right-click a square")
            Button("Edit Position Note", systemImage: "note.text") {
                noteDraft = model.annotationNote
                showingNoteEditor = true
            }.help("Edit position note")
            Button("Clear Arrows and Highlights", systemImage: "eraser") {
                model.clearPositionAnnotations()
                if tool.drawsArrows { tool = .arrow(from: nil) }
            }
            .disabled(model.annotationSquares.isEmpty && model.annotationArrows.isEmpty && tool.arrowStart == nil)
            .help("Clear arrows and highlights")
            Toggle(
                "Draw Move Arrows", systemImage: "arrow.up.right",
                isOn: Binding(
                    get: { tool.drawsArrows },
                    set: { tool = $0 ? .arrow(from: nil) : .move }
                )
            )
            .help("Draw move arrows, or right-drag between squares")
        }
        .toggleStyle(.button)
        .labelStyle(.iconOnly)
        .controlSize(.small)
    }

    #endif

    private func activateSquare(_ square: Int) {
        guard showsAnnotationControls else { return }
        boardFocused = true
        keyboardSquare = square
        tool.activate(square, on: model)
        #if os(macOS)
        tool = .move
        #endif
    }

    private func moveKeyboardCursor(horizontal: Int, vertical: Int) {
        let fileDelta = model.whiteAtBottom ? horizontal : -horizontal
        let rankDelta = model.whiteAtBottom ? vertical : -vertical
        if let next = Sq.make(Sq.file(keyboardSquare) + fileDelta, Sq.rank(keyboardSquare) + rankDelta) {
            keyboardSquare = next
        }
    }

    /// The square under a point in board coordinates, or nil off the board.
    private func square(at point: CGPoint, cell: CGFloat) -> Int? {
        guard cell > 0 else { return nil }
        let column = Int((point.x / cell).rounded(.down))
        let row = Int((point.y / cell).rounded(.down))
        guard (0..<8).contains(column), (0..<8).contains(row) else { return nil }
        return square(row: row, column: column)
    }

    private func dragGesture(cell: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("board"))
            .onChanged { value in
                if dragFrom == nil {
                    guard showsAnnotationControls, tool == .move, let s = square(at: value.startLocation, cell: cell),
                        model.beginDrag(s)
                    else { return }
                    dragFrom = s
                }
                dragPoint = value.location
            }
            .onEnded { value in
                defer { dragFrom = nil }
                guard tool == .move, let from = dragFrom else { return }
                let to = square(at: value.location, cell: cell)
                model.drop(from: from, to: to)
                // A flat drag has already carried the piece to its destination.
                if let leg = model.boardMotion?.legs.first, leg.from == from, leg.to == to {
                    droppedMove = model.boardMotion?.id
                }
            }
    }

    @ViewBuilder
    private func movingPieces(cell: CGFloat) -> some View {
        if let moving {
            MovingPieces(
                motion: moving, cell: cell, style: settings.pieceStyle,
                center: { center(of: $0, cell: cell) }
            ) {
                if self.moving?.id == moving.id { self.moving = nil }
            }
            .id(moving.id)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// The dragged piece, drawn under the pointer, and an outline on the square it would land on.
    @ViewBuilder
    private func dragOverlay(cell: CGFloat) -> some View {
        if let from = dragFrom, let piece = model.premoveBoard[from] {
            if let over = square(at: dragPoint, cell: cell), over != from {
                let row = model.whiteAtBottom ? 7 - Sq.rank(over) : Sq.rank(over)
                let column = model.whiteAtBottom ? Sq.file(over) : 7 - Sq.file(over)
                Rectangle()
                    .strokeBorder(Color.white.opacity(0.85), lineWidth: max(2, cell * 0.05))
                    .frame(width: cell, height: cell)
                    .offset(x: CGFloat(column) * cell, y: CGFloat(row) * cell)
                    .allowsHitTesting(false)
            }
            glyph(piece, cell: cell)
                .scaleEffect(1.12)
                .shadow(color: .black.opacity(0.35), radius: 4, y: 3)
                .frame(width: cell, height: cell)
                .offset(x: dragPoint.x - cell / 2, y: dragPoint.y - cell / 2)
                .allowsHitTesting(false)
        }
    }

    private func arrowOverlay(size: CGFloat) -> some View {
        Canvas { context, canvasSize in
            let cell = size / 8
            for arrow in displayArrows {
                let start = center(of: arrow.from, cell: cell)
                let end = center(of: arrow.to, cell: cell)
                var path = Path()
                path.move(to: start)
                path.addLine(to: end)
                context.stroke(
                    path, with: .color(Color.orange.opacity(0.88)),
                    style: StrokeStyle(lineWidth: max(4, cell * 0.11), lineCap: .round))
                let angle = atan2(end.y - start.y, end.x - start.x)
                let length = cell * 0.23
                let left = CGPoint(x: end.x - length * cos(angle - .pi / 6), y: end.y - length * sin(angle - .pi / 6))
                let right = CGPoint(x: end.x - length * cos(angle + .pi / 6), y: end.y - length * sin(angle + .pi / 6))
                var head = Path()
                head.move(to: end); head.addLine(to: left); head.addLine(to: right); head.closeSubpath()
                context.fill(head, with: .color(Color.orange.opacity(0.92)))
            }
            for (order, queued) in model.premoves.enumerated() {
                let from = center(of: queued.from, cell: cell)
                let to = center(of: queued.to, cell: cell)
                let angle = atan2(to.y - from.y, to.x - from.x)
                func point(_ origin: CGPoint, _ distance: CGFloat, _ turn: CGFloat = 0) -> CGPoint {
                    CGPoint(
                        x: origin.x + cell * distance * cos(angle + turn),
                        y: origin.y + cell * distance * sin(angle + turn))
                }
                let box = CGRect(x: 0, y: 0, width: cell * 0.84, height: cell * 0.84)
                for center in [from, to] {
                    let tile = box.offsetBy(dx: center.x - box.midX, dy: center.y - box.midY)
                    context.fill(Path(tile), with: .color(.red.opacity(0.22)))
                }
                var path = Path()
                path.addEllipse(in: box.offsetBy(dx: from.x - box.midX, dy: from.y - box.midY))
                path.addRect(box.offsetBy(dx: to.x - box.midX, dy: to.y - box.midY))
                path.move(to: point(from, 0.42))
                let tip = point(to, -0.19)
                path.addLine(to: tip)
                path.move(to: point(tip, -0.21, 0.68))
                path.addLine(to: tip)
                path.addLine(to: point(tip, -0.21, -0.68))
                for (color, width) in [(Color.black, CGFloat(0.11)), (Color.red, CGFloat(0.065))] {
                    context.stroke(
                        path, with: .color(color),
                        style: StrokeStyle(lineWidth: cell * width, lineCap: .round, lineJoin: .round))
                }
                let badge = CGPoint(x: to.x - cell * 0.29, y: to.y - cell * 0.29)
                let radius = cell * 0.16
                let disc = CGRect(x: badge.x - radius, y: badge.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: disc), with: .color(.black))
                let number = Text(String(order + 1)).font(.system(size: cell * 0.21, weight: .bold)).foregroundColor(
                    .white)
                context.draw(number, at: badge)
            }
            if let start = tool.arrowStart {
                let p = center(of: start, cell: cell)
                let rect = CGRect(x: p.x - cell * 0.3, y: p.y - cell * 0.3, width: cell * 0.6, height: cell * 0.6)
                context.stroke(Path(ellipseIn: rect), with: .color(.orange), lineWidth: 3)
            }
        }
        .allowsHitTesting(false)
    }

    private func center(of square: Int, cell: CGFloat) -> CGPoint {
        let row = model.whiteAtBottom ? 7 - Sq.rank(square) : Sq.rank(square)
        let column = model.whiteAtBottom ? Sq.file(square) : 7 - Sq.file(square)
        return CGPoint(x: (CGFloat(column) + 0.5) * cell, y: (CGFloat(row) + 0.5) * cell)
    }

    private func glyph(_ piece: Piece, cell: CGFloat) -> some View {
        PieceView(piece: piece, style: settings.pieceStyle, size: cell)
    }

    private func square(row: Int, column: Int) -> Int {
        BoardCoordinates.square(row: row, column: column, whiteAtBottom: model.whiteAtBottom) ?? 0
    }

    /// Board-wide highlights, computed once per render rather than once per square.
    struct Marks {
        let targets: Set<Int>
        let checkedKing: Int?
        let checkmateKing: Int?

        init(position: Position, targets: Set<Int>) {
            self.targets = targets
            let king = position.isInCheck ? position.kingSquare(of: position.sideToMove) : nil
            checkedKing = position.isCheckmate ? nil : king
            checkmateKing = position.isCheckmate ? king : nil
        }

        func checkAccessibilityValue(at square: Int) -> String? {
            if checkmateKing == square { return "Checkmate" }
            if checkedKing == square { return "King in check" }
            return nil
        }
    }

    @ViewBuilder
    private func squareArtwork(_ s: Int, row: Int, column: Int, cell: CGFloat, marks: Marks) -> some View {
        let isLight = (Sq.file(s) + Sq.rank(s)) % 2 == 1
        let piece = model.position.board[s]
        let isLastMove = settings.highlightLastMove && (model.lastMove.map { $0.from == s || $0.to == s } ?? false)
        let isSelected = model.selected == s
        let isTarget = settings.showLegalMoves && marks.targets.contains(s)
        let isCheckedKing = marks.checkedKing == s
        let isCheckmateKing = marks.checkmateKing == s
        let isHint = model.hint.map { $0.move.from == s || $0.move.to == s } ?? false

        ZStack {
            Rectangle().fill(isLight ? light : dark)
            if isLastMove { Rectangle().fill(Color.yellow.opacity(0.35)) }
            if model.annotationSquares.contains(s) { AnnotationHighlight(cell: cell) }
            if boardFocused && settings.boardPerspective == .flat && keyboardSquare == s {
                RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: 3).padding(2)
            }
            if isHint { Rectangle().fill(Color.blue.opacity(0.30)) }
            if isSelected {
                Rectangle().fill(settings.usesInk ? PlayInk.lemon.opacity(0.75) : Color.orange.opacity(0.45))
                if settings.usesInk { Rectangle().strokeBorder(PlayInk.black, lineWidth: 2).padding(3) }
            }
            if isCheckedKing {
                RadialGradient(
                    colors: [Color.orange.opacity(0.88), Color.orange.opacity(0.18), .clear], center: .center,
                    startRadius: 0, endRadius: cell * 0.62)
            }
            if isCheckmateKing {
                RadialGradient(
                    colors: [Color.red.opacity(0.98), Color.red.opacity(0.55), .clear], center: .center, startRadius: 0,
                    endRadius: cell * 0.72)
                RoundedRectangle(cornerRadius: cell * 0.08)
                    .stroke(Color.white.opacity(0.95), lineWidth: max(3, cell * 0.055))
                    .padding(cell * 0.07)
                RoundedRectangle(cornerRadius: cell * 0.13)
                    .stroke(Color.red, lineWidth: max(2, cell * 0.025))
                    .padding(cell * 0.015)
            }
            if let piece, moving?.legs.contains(where: { $0.to == s }) != true {
                // While dragged, the piece leaves a faint ghost on its square.
                glyph(piece, cell: cell)
                    .opacity(dragFrom == s ? 0.25 : 1)
            }
            if isTarget {
                if piece == nil {
                    Circle().fill(Color.black.opacity(0.22)).frame(width: cell * 0.3, height: cell * 0.3)
                } else {
                    Circle().stroke(Color.black.opacity(0.3), lineWidth: cell * 0.08).padding(cell * 0.04)
                }
            }
            if settings.showCoordinates && column == 0 {
                Text(String(Sq.rank(s) + 1))
                    .font(.system(size: cell * 0.16, weight: .semibold))
                    .foregroundStyle(settings.usesInk ? PlayInk.black : (isLight ? dark : light))
                    .background(settings.usesInk ? PlayInk.paper : .clear)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(cell * 0.05)
            }
            if settings.showCoordinates && row == 7 {
                Text(Sq.fileLetter(s))
                    .font(.system(size: cell * 0.16, weight: .semibold))
                    .foregroundStyle(settings.usesInk ? PlayInk.black : (isLight ? dark : light))
                    .background(settings.usesInk ? PlayInk.paper : .clear)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(cell * 0.05)
            }
        }
    }

    private func squareLabel(_ square: Int) -> String {
        let occupant = model.position.board[square]?.label ?? "empty"
        var label = "\(Sq.name(square)), \(occupant)"
        if model.lastMove?.to == square, let quality = model.displayedQuality {
            label += ", " + quality.explanation
        }
        let queued = model.premoves.map { $0.premoveDescription(at: square) }.joined()
        return label + queued
            + BoardAnnotationLabel.suffix(for: square, squares: model.annotationSquares, arrows: displayArrows)
    }

    private func squareValue(_ square: Int, marks: Marks) -> String {
        if model.selected == square { return "Selected" }
        if settings.showLegalMoves && marks.targets.contains(square) { return "Legal move destination" }
        if let check = marks.checkAccessibilityValue(at: square) { return check }
        if boardFocused && keyboardSquare == square { return "Keyboard focus" }
        return ""
    }

    private func squareHint(_ square: Int, marks: Marks) -> String {
        if tool == .highlight {
            return model.annotationSquares.contains(square) ? "Remove highlight." : "Highlight square."
        }
        if tool.drawsArrows {
            guard let from = tool.arrowStart else { return "Choose an arrow origin." }
            return from == square ? "Remove arrows from this square." : "Toggle arrow from \(Sq.name(from))."
        }
        if model.selected == square { return "Choose a highlighted legal destination." }
        if settings.showLegalMoves && marks.targets.contains(square) {
            return "Double-tap to move the selected piece here."
        }
        return "Double-tap to select this square or its piece."
    }

    private func squareView(_ s: Int, row: Int, column: Int, cell: CGFloat, marks: Marks, shared: Bool) -> some View {
        Group {
            if shared {
                Color.clear.overlay {
                    if boardFocused && keyboardSquare == s {
                        RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: 3).padding(2)
                    }
                }
            } else {
                squareArtwork(s, row: row, column: column, cell: cell, marks: marks)
            }
        }
        .frame(width: cell, height: cell)
        .contentShape(Rectangle())
        .onTapGesture { activateSquare(s) }
        // Keep the native focus control out of the artwork rendered by ImageRenderer.
        .accessibilityRepresentation {
            Button(squareLabel(s)) { activateSquare(s) }
                .accessibilityFocused($spokenSquare, equals: s)
                .accessibilityValue(squareValue(s, marks: marks))
                .accessibilityHint(squareHint(s, marks: marks))
        }
    }
}
