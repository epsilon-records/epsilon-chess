#if os(macOS)
import AppKit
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

    /// Real key events, because AppKit adds function and numeric-pad flags to arrows.
    @MainActor
    func testFocusedReviewBoardRoutesArrowAndSeekKeys() async throws {
        let settings = AppSettings.shared
        let previous = settings.boardPerspective
        defer { settings.boardPerspective = previous }
        settings.boardPerspective = .flat
        let game = try PGNImporter.importGame("1. e4 e5 *").game
        for flipped in [false, true] {
            let model = GameModel(competitive: false, record: game)
            model.flipped = flipped
            let white = model.whiteAtBottom
            let host = BoardHost(
                BoardView(model: model, showsAnnotationControls: false),
                size: CGSize(width: 324, height: 324 + BoardView.toolbarHeight))
            defer { host.close() }
            try await host.settle()
            host.click(CGPoint(x: 100, y: 200))
            try await host.settle()
            // The cursor starts on a1. Compare the squares repainted by each step.
            let start = try host.image()
            host.arrow(white ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey, keyCode: white ? 124 : 123)
            try await host.settle()
            let file = try host.image()
            XCTAssertEqual(BoardHost.changedSquares(start, file, whiteAtBottom: white), ["a1", "b1"])
            host.arrow(white ? NSUpArrowFunctionKey : NSDownArrowFunctionKey, keyCode: white ? 126 : 125)
            try await host.settle()
            XCTAssertEqual(BoardHost.changedSquares(file, try host.image(), whiteAtBottom: white), ["b1", "b2"])

            XCTAssertTrue(model.isHumanTurn)
            for (key, code) in [("\r", UInt16(36)), (" ", 49), ("h", 4)] {
                host.press(key, keyCode: code)
                try await host.settle()
                XCTAssertNil(model.selected)
            }
            host.press("[", keyCode: 23, flags: .option)
            try await host.settle()
            XCTAssertEqual(model.reviewPly, 1)
            XCTAssertNil(model.selected)
            XCTAssertTrue(model.annotationSquares.isEmpty)
            host.press("]", keyCode: 22, flags: .option)
            try await host.settle()
            XCTAssertNil(model.reviewPly)
            XCTAssertEqual(model.record.moves.map(\.uci), game.moves.map(\.uci))
        }
    }
}
#endif
