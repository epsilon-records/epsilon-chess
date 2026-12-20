import SwiftUI

/// The moves take the space left by the actual opening, banner and controls.
/// If even two rows won't fit, scroll the whole stack so a long legend stays reachable.
struct HistoryViewport<Heading: View, Moves: View>: View {
    @ViewBuilder let heading: Heading
    @ViewBuilder let moves: (CGSize) -> Moves

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 0) {
                heading.fixedSize(horizontal: false, vertical: true)
                GeometryReader { viewport in
                    ScrollView { moves(viewport.size) }
                }
                .frame(minHeight: 74, idealHeight: 74, maxHeight: .infinity)
            }
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        heading
                        moves(viewport.size)
                    }
                }
            }
        }
        .scrollIndicators(.visible, axes: .vertical)
    }
}

struct HistoryScrollSelection: ViewModifier {
    let ply: Int
    let size: CGSize
    let columns: [Range<Int>]
    let legendExpanded: Bool
    let reveal: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear(perform: reveal)
            .onChange(of: ply) { _, _ in reveal() }
            .onChange(of: size) { _, _ in reveal() }
            .onChange(of: columns) { _, _ in reveal() }
            // The standalone scroller keeps its height when the legend closes.
            .onChange(of: legendExpanded) { _, expanded in
                if !expanded { reveal() }
            }
    }
}
