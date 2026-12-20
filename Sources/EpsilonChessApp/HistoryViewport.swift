import SwiftUI

/// The moves take the space left by the actual opening, banner and controls.
/// If even two rows won't fit, scroll the whole stack so a long legend stays reachable.
struct HistoryViewport<Heading: View, Moves: View>: View {
    @ViewBuilder let heading: Heading
    @ViewBuilder let moves: Moves

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 0) {
                heading.fixedSize(horizontal: false, vertical: true)
                ScrollView { moves }
                    .frame(minHeight: 74, idealHeight: 74, maxHeight: .infinity)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heading
                    moves
                }
            }
        }
        .scrollIndicators(.visible, axes: .vertical)
    }
}
