import ChessCore
import SwiftUI

/// Queen over the destination, other pieces and Cancel extending toward the board interior.
struct PromotionLayout {
    let cell: CGFloat
    let center: CGPoint
    let opensUp: Bool

    init(square: BoardGridCoordinate, size: CGFloat, projected: CGPoint? = nil) {
        let side = size / 8
        let anchor = projected ?? CGPoint(x: (CGFloat(square.column) + 0.5) * side,
                                          y: (CGFloat(square.row) + 0.5) * side)
        cell = side
        opensUp = anchor.y > size / 2
        let y = anchor.y + (opensUp ? -2 : 2) * side
        center = CGPoint(x: min(max(anchor.x, side / 2), size - side / 2),
                         y: min(max(y, side * 2.5), size - side * 2.5))
    }

    var rows: [PieceKind?] {
        let choices: [PieceKind?] = GameModel.Promotion.kinds.map { Optional($0) } + [nil]
        return opensUp ? Array(choices.reversed()) : choices
    }
}

struct PromotionPicker: View {
    let model: GameModel
    let choice: GameModel.Promotion
    let layout: PromotionLayout
    @FocusState private var focusedRow: Int?
    @AccessibilityFocusState private var spokenRow: Int?

    var body: some View {
        ZStack {
            Color.black.opacity(0.26)
                .onTapGesture { cancel() }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                ForEach(layout.rows.indices, id: \.self) { index in
                    row(index)
                }
            }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .shadow(radius: 5)
            .position(layout.center)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pawn promotion on \(Sq.name(choice.to))")
        .accessibilityAction(.escape) { cancel() }
        .onAppear {
            let queen = layout.rows.firstIndex(of: .queen)
            focusedRow = queen
            spokenRow = queen
        }
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(.return) { activateFocused() }
        .onKeyPress(.space) { activateFocused() }
        .onKeyPress(.escape) { cancel(); return .handled }
    }

    private func row(_ index: Int) -> some View {
        let kind = layout.rows[index]
        let label = kind.map { "Promote \(choice.color.name) pawn on \(Sq.name(choice.to)) to \($0.name)" }
            ?? "Cancel promotion"
        return Button {
            activate(kind)
        } label: {
            ZStack {
                if let kind {
                    PieceView(piece: Piece(kind, choice.color), style: AppSettings.shared.pieceStyle,
                              size: layout.cell * 0.86)
                } else {
                    Image(systemName: "xmark").font(.system(size: layout.cell * 0.35, weight: .semibold))
                }
            }
            .frame(width: layout.cell, height: layout.cell)
            .contentShape(Rectangle())
            .overlay {
                if focusedRow == index {
                    RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($focusedRow, equals: index)
        .accessibilityFocused($spokenRow, equals: index)
        .accessibilityLabel(Text(label))
        .help(Text(label))
        .keyboardShortcut(kind.map { KeyEquivalent(Character($0.sanLetter.lowercased())) } ?? .escape, modifiers: [])
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        guard let index = focusedRow else { return .ignored }
        focusedRow = (index + delta + layout.rows.count) % layout.rows.count
        return .handled
    }

    private func activateFocused() -> KeyPress.Result {
        guard let index = focusedRow else { return .ignored }
        activate(layout.rows[index])
        return .handled
    }

    private func activate(_ kind: PieceKind?) {
        guard let kind else { cancel(); return }
        model.choosePromotion(kind, for: choice)
    }

    private func cancel() {
        guard model.promotionChoices?.id == choice.id else { return }
        model.cancelPremove()
    }
}
