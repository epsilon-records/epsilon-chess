import ChessCore
import SwiftUI

/// Describes a square's marks, which are otherwise only drawn.
enum BoardAnnotationLabel {
    static func suffix(for square: Int, squares: Set<Int>, arrows: [(from: Int, to: Int)]) -> String {
        let targets = arrows.filter { $0.from == square }.map { Sq.name($0.to) }.sorted()
        return (squares.contains(square) ? ", highlighted" : "")
            + (targets.isEmpty ? "" : ", arrow to " + targets.joined(separator: " and "))
    }
}

#if os(macOS)
/// Floats in the strip above the board, so it never covers a square or resizes the grid.
struct AnnotationToolbar: View {
    let model: GameModel
    let perform: (AnnotationCommand) -> Void
    let editNote: () -> Void

    var body: some View {
        HStack(spacing: 1) {
            button(.undo, "arrow.uturn.backward")
            button(.clearArrows, "arrow.up.right", count: model.annotationArrows.count)
            button(.clearHighlights, "square.fill", count: model.annotationSquares.count)
            button(.clearMarks, "eraser")
            Button(action: editNote) { icon("note.text") }
                .disabled(!BoardAnnotationTarget.isEnabled(on: model))
                .accessibilityLabel("Edit Position Note")
                .help("Edit Position Note (N)")
        }
        .buttonStyle(AnnotationButtonStyle())
        .padding(.horizontal, 4)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.18)) }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Annotations")
    }

    private func button(_ command: AnnotationCommand, _ symbol: String, count: Int? = nil) -> some View {
        Button {
            perform(command)
        } label: {
            if let count {
                HStack(spacing: 3) {
                    Image(systemName: symbol)
                    Text("\(count)").monospacedDigit()
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
                .padding(.horizontal, 5)
                .frame(minWidth: 28, minHeight: 28)
            } else {
                icon(symbol)
            }
        }
        .disabled(!command.isAvailable(on: model))
        .accessibilityLabel(command.title)
        .accessibilityValue(count.map(String.init) ?? "")
        .help("\(command.title) (\(command.keyHint))")
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).frame(width: 28, height: 28)
    }
}

private struct AnnotationButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary.opacity(isEnabled ? 1 : 0.35))
            .contentShape(Rectangle())
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 5))
    }
}
#endif
