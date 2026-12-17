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
}

struct BoardView: View {
    let model: GameModel

    /// The square a piece is being dragged from, and where the pointer is now (board coordinates).
    @State private var dragFrom: Int?
    @State private var dragPoint: CGPoint = .zero
    @State private var arrowMode = false
    @State private var squareAnnotationMode = false
    @State private var showingNoteEditor = false
    @State private var noteDraft = ""
    @State private var arrowStart: Int?
    @State private var arrows: [(from: Int, to: Int)] = []
    @State private var keyboardSquare = 0
    @FocusState private var boardFocused: Bool

    private let settings = AppSettings.shared
    private var light: Color { settings.boardTheme.light }
    private var dark: Color { settings.boardTheme.dark }
    private var displayArrows: [(from: Int, to: Int)] { model.annotationArrows.map { (from: $0.from, to: $0.to) } + arrows }

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let cell = size / 8
            let marks = Marks(
                targets: model.legalTargets,
                checkedKing: model.position.isInCheck && !model.position.legalMoves().isEmpty ? model.position.kingSquare(of: model.position.sideToMove) : nil,
                checkmateKing: model.position.isInCheck && model.position.legalMoves().isEmpty ? model.position.kingSquare(of: model.position.sideToMove) : nil
            )
            Group {
                if settings.boardPerspective == .flat {
                    VStack(spacing: 0) {
                        ForEach(0..<8, id: \.self) { row in
                            HStack(spacing: 0) {
                                ForEach(0..<8, id: \.self) { column in
                                    squareView(square(row: row, column: column), row: row, column: column, cell: cell, marks: marks)
                                }
                            }
                        }
                    }
                    .frame(width: size, height: size)
                    .overlay(alignment: .topLeading) { dragOverlay(cell: cell) }
                    .overlay { arrowOverlay(size: size) }
                    .overlay(alignment: .topLeading) { annotationControls }
                    .overlay(alignment: .topTrailing) {
                        Button { arrowMode.toggle(); squareAnnotationMode = false; arrowStart = nil } label: {
                            Image(systemName: arrowMode ? "arrow.up.right.circle.fill" : "arrow.up.right.circle")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(arrowMode ? Color.black : Color.white)
                                .padding(8)
                                .background(arrowMode ? Color.orange : Color.black.opacity(0.55), in: Circle())
                        }
                        .buttonStyle(.plain).padding(8).help("Draw move arrows")
                    }
                    .coordinateSpace(name: "board")
                    .gesture(dragGesture(cell: cell))
                } else {
                    SceneKitBoardView(
                        pieces: model.position.board,
                        whiteAtBottom: model.whiteAtBottom,
                        theme: settings.boardTheme,
                        perspective: settings.boardPerspective,
                        overlays: BoardOverlayState(badgeSquare: model.lastMove?.to, badge: model.displayedQuality, selectedSquare: model.selected, keyboardSquare: boardFocused ? keyboardSquare : nil, legalTargets: marks.targets, showLegalMoves: settings.showLegalMoves, lastMoveSquares: settings.highlightLastMove ? Set([model.lastMove?.from, model.lastMove?.to].compactMap { $0 }) : [], checkedKing: marks.checkedKing, checkmateKing: marks.checkmateKing, hintSquares: model.hint.map { Set([$0.move.from, $0.move.to]) } ?? [], arrows: displayArrows, annotationSquares: model.annotationSquares),
                        onSquareTap: { square in
                            boardFocused = true
                            keyboardSquare = square
                            if squareAnnotationMode {
                                model.toggleAnnotationSquare(square)
                            } else if arrowMode {
                                if let from = arrowStart {
                                    if from == square {
                                        model.removeAnnotationArrows(from: square)
                                        arrows.removeAll { $0.from == square }
                                    } else {
                                        model.addAnnotationArrow(from: from, to: square)
                                    }
                                    arrowStart = nil
                                } else {
                                    arrowStart = square
                                }
                            } else {
                                model.tap(square)
                            }
                        },
                        onBeginDrag: { square in
                            guard !arrowMode && !squareAnnotationMode else { return false }
                            boardFocused = true
                            keyboardSquare = square
                            return model.beginDrag(square)
                        },
                        onDrop: { from, to in
                            model.drop(from: from, to: to)
                        }
                    )
                    .frame(width: size, height: size)
                    .overlay(alignment: .topTrailing) {
                        Button { arrowMode.toggle(); squareAnnotationMode = false; arrowStart = nil } label: {
                            Image(systemName: arrowMode ? "arrow.up.right.circle.fill" : "arrow.up.right.circle")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(arrowMode ? Color.black : Color.white)
                                .padding(8)
                                .background(arrowMode ? Color.orange : Color.black.opacity(0.55), in: Circle())
                        }
                        .buttonStyle(.plain).padding(8).help("Draw move arrows")
                    }
                    .overlay(alignment: .topLeading) { annotationControls }
                }
            }
            .overlay(alignment: .top) {
            if marks.checkmateKing != nil {
                Text("CHECKMATE")
                    .font(.system(size: max(11, size * 0.026), weight: .black, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.red.opacity(0.94), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.45), radius: 5, y: 2)
                    .padding(.top, 10)
                    .accessibilityLabel("Checkmate")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .task(id: settings.liveQuality) { model.qualityPreferenceChanged() }
            .alert("Position note", isPresented: $showingNoteEditor) {
                TextField("Add a note", text: $noteDraft)
                Button("Save") { model.setAnnotationNote(noteDraft) }
                Button("Cancel", role: .cancel) { }
            } message: { Text("Notes are saved with this position on this device.") }
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(model.isReviewing ? Color.orange : Color.primary.opacity(0.16), lineWidth: model.isReviewing ? 4 : 1)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                if let ply = model.reviewPly {
                    Label("HISTORICAL POSITION · \(ply)/\(model.record.moves.count) PLY", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: max(11, size * 0.024), weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.85), in: Capsule())
                        .padding(.bottom, 10)
                        .allowsHitTesting(false)
                }
            }
            // Keep the destination visible above the review and checkmate banners.
            .overlay {
                if settings.boardPerspective == .flat {
                    qualityOverlay(cell: cell)
                        .animation(.easeOut(duration: 0.16), value: model.displayedQuality)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .shadow(color: Color.black.opacity(0.10), radius: 3, x: 0, y: 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .padding(2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chess board, \(settings.boardPerspective.name) perspective\(model.isReviewing ? ", historical position" : ", live position")")
        .accessibilityValue(settings.boardPerspective == .flat ? "" : destinationFeedback)
        .accessibilityHint("Click the board to focus it. Use arrow keys to move the keyboard square, then Return or Space to select or move.")
        .focusable()
        .focused($boardFocused)
        .onKeyPress(.leftArrow) { moveKeyboardCursor(horizontal: -1, vertical: 0); return .handled }
        .onKeyPress(.rightArrow) { moveKeyboardCursor(horizontal: 1, vertical: 0); return .handled }
        .onKeyPress(.upArrow) { moveKeyboardCursor(horizontal: 0, vertical: 1); return .handled }
        .onKeyPress(.downArrow) { moveKeyboardCursor(horizontal: 0, vertical: -1); return .handled }
        .onKeyPress(.return) { model.tap(keyboardSquare); return .handled }
        .onKeyPress(.space) { model.tap(keyboardSquare); return .handled }
        .onKeyPress(.escape) {
            model.cancelPremove()
            model.cancelPendingMove()
            model.promotionChoices = nil
            return .handled
        }
        .overlay(alignment: .topLeading) {
            if boardFocused && settings.boardPerspective != .flat {
                Text("Keyboard square: \(Sq.name(keyboardSquare))")
                    .font(.caption.weight(.semibold))
                    .padding(7)
                    .background(.regularMaterial, in: Capsule())
                    .padding(8)
            }
        }
    }


    @ViewBuilder
    private func qualityOverlay(cell: CGFloat) -> some View {
        if let move = model.lastMove, let quality = model.displayedQuality {
            let point = center(of: move.to, cell: cell)
            let diameter = MoveQuality.diameter(cell: cell)
            let offset = (cell - diameter) / 2
            Text(quality.symbol)
                .font(.system(size: diameter * 0.48, weight: .heavy))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background(Color.black, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                .position(x: point.x + offset, y: point.y - offset)
                .transition(.scale.combined(with: .opacity))
        }
    }

    private var destinationFeedback: String {
        guard let move = model.lastMove, let quality = model.displayedQuality else { return "" }
        return Sq.name(move.to) + ", " + quality.explanation
    }

    private var annotationControls: some View {
        HStack(spacing: 5) {
            Button { squareAnnotationMode.toggle(); arrowMode = false; arrowStart = nil } label: {
                Image(systemName: squareAnnotationMode ? "square.fill" : "square.dashed")
                    .foregroundStyle(squareAnnotationMode ? Color.white : Color.primary)
                    .padding(7).background(squareAnnotationMode ? Color.purple : Color.primary.opacity(0.12), in: Circle())
            }.buttonStyle(.plain).help("Highlight squares")
            Button { noteDraft = model.annotationNote; showingNoteEditor = true } label: {
                Image(systemName: "note.text").foregroundStyle(Color.primary).padding(7).background(Color.primary.opacity(0.12), in: Circle())
            }.buttonStyle(.plain).help("Edit position note")
            if !model.annotationSquares.isEmpty || !model.annotationArrows.isEmpty || !model.annotationNote.isEmpty {
                Button { model.clearPositionAnnotations(); arrows.removeAll() } label: {
                    Image(systemName: "eraser").foregroundStyle(Color.primary).padding(7).background(Color.primary.opacity(0.12), in: Circle())
                }.buttonStyle(.plain).help("Clear position annotations")
            }
        }.padding(8)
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
                    guard let s = square(at: value.startLocation, cell: cell), model.beginDrag(s) else { return }
                    dragFrom = s
                }
                dragPoint = value.location
            }
            .onEnded { value in
                defer { dragFrom = nil }
                guard let from = dragFrom else { return }
                model.drop(from: from, to: square(at: value.location, cell: cell))
            }
    }

    /// The dragged piece, drawn under the pointer, and an outline on the square it would land on.
    @ViewBuilder
    private func dragOverlay(cell: CGFloat) -> some View {
        if let from = dragFrom, let piece = model.position.board[from] {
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
                context.stroke(path, with: .color(Color.orange.opacity(0.88)), style: StrokeStyle(lineWidth: max(4, cell * 0.11), lineCap: .round))
                let angle = atan2(end.y - start.y, end.x - start.x)
                let length = cell * 0.23
                let left = CGPoint(x: end.x - length * cos(angle - .pi / 6), y: end.y - length * sin(angle - .pi / 6))
                let right = CGPoint(x: end.x - length * cos(angle + .pi / 6), y: end.y - length * sin(angle + .pi / 6))
                var head = Path()
                head.move(to: end); head.addLine(to: left); head.addLine(to: right); head.closeSubpath()
                context.fill(head, with: .color(Color.orange.opacity(0.92)))
            }
            if let start = arrowStart {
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
    private struct Marks {
        let targets: Set<Int>
        let checkedKing: Int?
        let checkmateKing: Int?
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
            if model.annotationSquares.contains(s) { Rectangle().fill(Color.purple.opacity(0.32)) }
            if boardFocused && settings.boardPerspective == .flat && keyboardSquare == s {
                RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: 3).padding(2)
            }
            if isHint { Rectangle().fill(Color.blue.opacity(0.30)) }
            if isSelected { Rectangle().fill(Color.orange.opacity(0.45)) }
            if isCheckedKing {
                RadialGradient(colors: [Color.orange.opacity(0.88), Color.orange.opacity(0.18), .clear], center: .center, startRadius: 0, endRadius: cell * 0.62)
            }
            if isCheckmateKing {
                RadialGradient(colors: [Color.red.opacity(0.98), Color.red.opacity(0.55), .clear], center: .center, startRadius: 0, endRadius: cell * 0.72)
                RoundedRectangle(cornerRadius: cell * 0.08)
                    .stroke(Color.white.opacity(0.95), lineWidth: max(3, cell * 0.055))
                    .padding(cell * 0.07)
                RoundedRectangle(cornerRadius: cell * 0.13)
                    .stroke(Color.red, lineWidth: max(2, cell * 0.025))
                    .padding(cell * 0.015)
            }
            if let piece {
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
                    .foregroundStyle(isLight ? dark : light)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(cell * 0.05)
            }
            if settings.showCoordinates && row == 7 {
                Text(Sq.fileLetter(s))
                    .font(.system(size: cell * 0.16, weight: .semibold))
                    .foregroundStyle(isLight ? dark : light)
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
        return label
    }

    private func squareValue(_ square: Int, marks: Marks) -> String {
        if model.selected == square { return "Selected" }
        if settings.showLegalMoves && marks.targets.contains(square) { return "Legal move destination" }
        if marks.checkmateKing == square { return "Checkmate" }
        if marks.checkedKing == square { return "King in check" }
        if boardFocused && keyboardSquare == square { return "Keyboard focus" }
        return ""
    }

    private func squareHint(_ square: Int, marks: Marks) -> String {
        if model.selected == square { return "Choose a highlighted legal destination." }
        if settings.showLegalMoves && marks.targets.contains(square) {
            return "Double-tap to move the selected piece here."
        }
        return "Double-tap to select this square or its piece."
    }

    private func squareView(_ s: Int, row: Int, column: Int, cell: CGFloat, marks: Marks) -> some View {
        squareArtwork(s, row: row, column: column, cell: cell, marks: marks)
            .frame(width: cell, height: cell)
            .contentShape(Rectangle())
            .onTapGesture {
                boardFocused = true
                keyboardSquare = s
                if squareAnnotationMode { model.toggleAnnotationSquare(s) }
                else if arrowMode {
                    if let from = arrowStart {
                        if from == s { model.removeAnnotationArrows(from: s); arrows.removeAll { $0.from == s } }
                        else { model.addAnnotationArrow(from: from, to: s) }
                        arrowStart = nil
                    } else { arrowStart = s }
                } else { model.tap(s) }
            }
            .accessibilityElement()
            .accessibilityLabel(squareLabel(s))
            .accessibilityValue(squareValue(s, marks: marks))
            .accessibilityHint(squareHint(s, marks: marks))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { if !arrowMode { model.tap(s) } }
    }
}
