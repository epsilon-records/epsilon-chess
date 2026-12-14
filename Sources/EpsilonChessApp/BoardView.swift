import ChessCore
import SwiftUI

struct BoardView: View {
    let model: GameModel

    /// The square a piece is being dragged from, and where the pointer is now (board coordinates).
    @State private var dragFrom: Int?
    @State private var dragPoint: CGPoint = .zero
    @State private var arrowMode = false
    @State private var arrowStart: Int?
    @State private var arrows: [(from: Int, to: Int)] = []
    @State private var cameraTilt: Double = 24
    @State private var cameraYaw: Double = -7
    @State private var cameraZoom: CGFloat = 1

    private let settings = AppSettings.shared
    private var light: Color { settings.boardTheme.light }
    private var dark: Color { settings.boardTheme.dark }

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let cell = size / 8
            let marks = Marks(
                targets: model.legalTargets,
                checkedKing: model.position.isInCheck ? model.position.kingSquare(of: model.position.sideToMove) : nil
            )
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
            .overlay(alignment: .topTrailing) {
                Button { arrowMode.toggle(); arrowStart = nil } label: {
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
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.16), lineWidth: 1))
            .compositingGroup()
            .rotation3DEffect(.degrees(cameraTilt), axis: (x: 1, y: 0, z: 0), perspective: 0.62)
            .rotation3DEffect(.degrees(cameraYaw), axis: (x: 0, y: 1, z: 0), perspective: 0.62)
            .scaleEffect(cameraZoom)
            .shadow(color: Color.black.opacity(0.58), radius: settings.boardPerspective == .cinematic ? 28 : 18, x: 0, y: settings.boardPerspective.depth)
            .overlay(alignment: .bottom) {
                if settings.boardPerspective != .flat {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(LinearGradient(colors: [Color(red: 0.32, green: 0.22, blue: 0.12), Color(red: 0.08, green: 0.07, blue: 0.06)], startPoint: .top, endPoint: .bottom))
                        .frame(height: settings.boardPerspective.depth)
                        .offset(y: settings.boardPerspective.depth)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .padding(.horizontal, settings.boardPerspective == .cinematic ? 12 : 4)
        .padding(.vertical, settings.boardPerspective == .flat ? 4 : 20)
        .accessibilityLabel("Chess board, \(settings.boardPerspective.name) perspective")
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
            for arrow in arrows {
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
        let rank = model.whiteAtBottom ? 7 - row : row
        let file = model.whiteAtBottom ? column : 7 - column
        return rank * 8 + file
    }

    /// Board-wide highlights, computed once per render rather than once per square.
    private struct Marks {
        let targets: Set<Int>
        let checkedKing: Int?
    }

    @ViewBuilder
    private func squareView(_ s: Int, row: Int, column: Int, cell: CGFloat, marks: Marks) -> some View {
        let isLight = (Sq.file(s) + Sq.rank(s)) % 2 == 1
        let piece = model.position.board[s]
        let isLastMove = settings.highlightLastMove && (model.lastMove.map { $0.from == s || $0.to == s } ?? false)
        let isSelected = model.selected == s
        let isTarget = settings.showLegalMoves && marks.targets.contains(s)
        let isCheckedKing = marks.checkedKing == s
        let isHint = model.hint.map { $0.move.from == s || $0.move.to == s } ?? false

        ZStack {
            Rectangle().fill(isLight ? light : dark)
            if isLastMove { Rectangle().fill(Color.yellow.opacity(0.35)) }
            if isHint { Rectangle().fill(Color.blue.opacity(0.30)) }
            if isSelected { Rectangle().fill(Color.orange.opacity(0.45)) }
            if isCheckedKing {
                RadialGradient(colors: [Color.red.opacity(0.85), .clear], center: .center, startRadius: 0, endRadius: cell * 0.6)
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
        .frame(width: cell, height: cell)
        .contentShape(Rectangle())
        .onTapGesture {
            if arrowMode {
                if let from = arrowStart {
                    if from == s { arrows.removeAll { $0.from == s } }
                    else { arrows.append((from: from, to: s)) }
                    arrowStart = nil
                } else { arrowStart = s }
            } else { model.tap(s) }
        }
        .accessibilityElement()
        .accessibilityLabel(Sq.name(s) + (piece.map { ", \($0.label)" } ?? ""))
        .accessibilityAddTraits(.isButton)
    }
}
