#if os(macOS)
import ChessCore
import SwiftUI

enum ReviewNavigation {
    static func destination(_ key: KeyEquivalent, from square: Int, whiteBelow: Bool) -> Int? {
        let direction = whiteBelow ? 1 : -1
        let file = Sq.file(square), rank = Sq.rank(square)
        switch key {
        case .leftArrow: return Sq.make(file - direction, rank) ?? square
        case .rightArrow: return Sq.make(file + direction, rank) ?? square
        case .upArrow: return Sq.make(file, rank + direction) ?? square
        case .downArrow: return Sq.make(file, rank - direction) ?? square
        default: return nil
        }
    }

    @MainActor
    static func seek(_ delta: Int, on model: GameModel) -> Bool {
        let count = model.record.moves.count
        let target = (model.reviewPly ?? count) + delta
        guard model.canOpenAnalysis, (0...count).contains(target) else { return false }
        model.reviewMove(target)
        return true
    }
}
#endif
