#if os(macOS)
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class ReviewNavigationTests: XCTestCase {
    @MainActor
    func testReadOnlyTraversalAndSeek() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 *").game
        let model = GameModel(competitive: false, record: game)
        for flipped in [false, true] {
            model.flipped = flipped
            let white = model.whiteAtBottom
            let first = white ? 56 : 7
            var visited = Set<Int>()
            var cursor = first
            for row in 0..<8 {
                for step in 0..<8 {
                    let column = row.isMultiple(of: 2) ? step : 7 - step
                    let expected = white ? (7 - row) * 8 + column : row * 8 + 7 - column
                    XCTAssertEqual(cursor, expected)
                    XCTAssertTrue(visited.insert(cursor).inserted)
                    let key: KeyEquivalent = row.isMultiple(of: 2) ? .rightArrow : .leftArrow
                    let next = ReviewNavigation.destination(key, from: cursor, whiteBelow: white)
                    if step == 7 { XCTAssertEqual(next, cursor) }
                    cursor = try XCTUnwrap(next)
                }
                cursor = try XCTUnwrap(ReviewNavigation.destination(.downArrow, from: cursor, whiteBelow: white))
            }
            XCTAssertEqual(visited.count, 64)
            for key: KeyEquivalent in [.return, .space, .escape, "h", "a", "c"] {
                XCTAssertNil(ReviewNavigation.destination(key, from: cursor, whiteBelow: white))
            }
            XCTAssertTrue(ReviewNavigation.seek(-1, on: model))
            XCTAssertEqual(model.position.fen, game.position(atPly: 2)?.fen)
            XCTAssertTrue(ReviewNavigation.seek(1, on: model))
            XCTAssertFalse(ReviewNavigation.seek(1, on: model))
            XCTAssertNil(model.reviewPly)
            XCTAssertEqual(model.record.current.fen, game.current.fen)
            XCTAssertEqual(model.record.moves.map(\.uci), game.moves.map(\.uci))
            XCTAssertNil(model.selected)
        }
        let live = GameModel(competitive: true, record: game)
        XCTAssertFalse(ReviewNavigation.seek(-1, on: live))
        XCTAssertNil(live.reviewPly)
    }
}
#endif
