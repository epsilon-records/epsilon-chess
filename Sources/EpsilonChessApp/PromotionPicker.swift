import ChessCore
import SwiftUI

/// Row offsets change on flips and camera motion. Focus follows the action.
enum PromotionAction: Hashable {
    case piece(PieceKind)
    case cancel

    @MainActor
    func activate(on model: GameModel, for choice: GameModel.Promotion) {
        guard model.promotionChoices?.id == choice.id else { return }
        switch self {
        case .piece(let kind): model.choosePromotion(kind, for: choice)
        case .cancel: model.cancelPremove()
        }
    }

    var kind: PieceKind? {
        if case .piece(let kind) = self { return kind }
        return nil
    }
}

/// Queen over the destination, other pieces and Cancel extending toward the board interior.
struct PromotionLayout {
    let cell: CGFloat
    let center: CGPoint
    let opensUp: Bool

    init(square: BoardGridCoordinate, size: CGFloat, projected: CGPoint? = nil) {
        let side = size / 8
        let anchor =
            projected
            ?? CGPoint(
                x: (CGFloat(square.column) + 0.5) * side,
                y: (CGFloat(square.row) + 0.5) * side)
        cell = side
        opensUp = anchor.y > size / 2
        let y = anchor.y + (opensUp ? -2 : 2) * side
        center = CGPoint(
            x: min(max(anchor.x, side / 2), size - side / 2),
            y: min(max(y, side * 2.5), size - side * 2.5))
    }

    var rows: [PromotionAction] {
        let choices = GameModel.Promotion.kinds.map(PromotionAction.piece) + [.cancel]
        return opensUp ? Array(choices.reversed()) : choices
    }

    func stepping(from action: PromotionAction, by delta: Int) -> PromotionAction {
        let actions = rows
        guard let index = actions.firstIndex(of: action) else { return action }
        return actions[(index + delta + actions.count) % actions.count]
    }
}

struct PromotionPicker: View {
    let model: GameModel
    let choice: GameModel.Promotion
    let layout: PromotionLayout
    @FocusState private var focusedRow: PromotionAction?
    @AccessibilityFocusState private var spokenRow: PromotionAction?

    var body: some View {
        ZStack {
            Color.black.opacity(0.26)
                .onTapGesture { cancel() }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                ForEach(layout.rows, id: \.self) { action in
                    row(action)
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
            focusedRow = .piece(.queen)
            spokenRow = .piece(.queen)
        }
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(.return) { activateFocused() }
        .onKeyPress(.space) { activateFocused() }
        .onKeyPress(.escape) {
            cancel(); return .handled
        }
    }

    private func row(_ action: PromotionAction) -> some View {
        let kind = action.kind
        let label =
            kind.map { "Promote \(choice.color.name) pawn on \(Sq.name(choice.to)) to \($0.name)" }
            ?? "Cancel promotion"
        return Button {
            action.activate(on: model, for: choice)
        } label: {
            ZStack {
                if let kind {
                    PieceView(
                        piece: Piece(kind, choice.color), style: AppSettings.shared.pieceStyle,
                        size: layout.cell * 0.86)
                } else {
                    Image(systemName: "xmark").font(.system(size: layout.cell * 0.35, weight: .semibold))
                }
            }
            .frame(width: layout.cell, height: layout.cell)
            .contentShape(Rectangle())
            .overlay {
                if focusedRow == action {
                    RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($focusedRow, equals: action)
        .accessibilityFocused($spokenRow, equals: action)
        .accessibilityLabel(Text(label))
        .help(Text(label))
        .keyboardShortcut(kind.map { KeyEquivalent(Character($0.sanLetter.lowercased())) } ?? .escape, modifiers: [])
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        guard let action = focusedRow else { return .ignored }
        focusedRow = layout.stepping(from: action, by: delta)
        return .handled
    }

    private func activateFocused() -> KeyPress.Result {
        guard let action = focusedRow else { return .ignored }
        action.activate(on: model, for: choice)
        return .handled
    }

    private func cancel() {
        PromotionAction.cancel.activate(on: model, for: choice)
    }
}
