#if os(macOS)
import SwiftUI

struct GameColumns {
    enum Panels { case split, stacked, popover }
    static let headerHeight: CGFloat = 88
    let panels: Panels
    let board: CGFloat
    let gap: CGFloat
    let history: CGFloat
    let reasoning: CGFloat

    @MainActor
    init(size: CGSize) {
        let width = max(0, size.width)
        board = max(0, min(size.height - BoardView.toolbarHeight, width))
        let spare = width - board
        if spare >= 424 {
            panels = .split
            gap = spare >= 520 ? 10 : 4
            let panes = spare - 2 * gap
            history = max(208, (panes * 0.48).rounded(.down))
            reasoning = panes - history
        } else if spare >= 244 {
            panels = .stacked
            gap = 4
            history = spare - gap
            reasoning = 0
        } else {
            panels = .popover
            gap = 0
            history = 0
            reasoning = 0
        }
    }
}
#endif
