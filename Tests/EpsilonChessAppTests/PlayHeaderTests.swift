#if os(macOS)
import AppKit
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class PlayHeaderTests: XCTestCase {
    @MainActor
    func testHistoryRuleSpansTheRowGapAtBothSidebarWidths() async throws {
        for width in [224, 256] {
            for scheme in [ColorScheme.light, .dark] {
                let content = Color.clear.frame(width: CGFloat(width), height: 71)
                    .overlay { HistoryColumnRule() }
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 1
                let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                XCTAssertEqual(pixels.pixelsWide, width)
                for y in [10, 35, 60] {
                    let center = width / 2
                    for x in (center - 2)...(center + 1) {
                        let color = try XCTUnwrap(pixels.colorAt(x: x, y: y))
                        if x == center - 1 || x == center {
                            XCTAssertGreaterThan(color.alphaComponent, 0.2)
                        } else {
                            XCTAssertEqual(color.alphaComponent, 0)
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testReviewNamesTheMoveJustPlayedAndKeepsProgressSeparate() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 *").game
        let model = GameModel(competitive: false, record: game)
        for (ply, expected) in [(0, "Starting position"), (1, "White’s move 1"), (2, "Black’s move 1")] {
            model.reviewMove(ply)
            XCTAssertEqual(model.status, expected)
        }
        XCTAssertEqual(
            HistoryRows.progressLabel(ply: 0, count: 1),
            "Starting position, 0 of 1 ply. A ply is one move by one player.")
        XCTAssertEqual(
            HistoryRows.progressLabel(ply: 47, count: 48),
            "Historical position, 47 of 48 plies. A ply is one move by one player.")
    }

    func testReviewUsesTheScoresheetNumberEvenWhenBlackStarts() {
        let history = HistoryRows(count: 48, blackStarts: true)
        XCTAssertEqual(history.reviewTitle(ply: 1, firstMove: 24), "Black’s move 24")
        XCTAssertEqual(history.reviewTitle(ply: 2, firstMove: 24), "White’s move 25")
    }

    func testSameNotationIsDistinguishableWhenNavigatingByVoiceOver() {
        XCTAssertEqual(
            HistoryRows.spokenMove(number: 3, side: .white, san: "Nxe5", quality: nil),
            "Move 3, White, Nxe5")
        XCTAssertEqual(
            HistoryRows.spokenMove(number: 3, side: .black, san: "Nxe5", quality: nil),
            "Move 3, Black, Nxe5")
    }

    func testLeftColumnUsesEveryCompleteRowBeforeOverflow() {
        // Three 34-point turns with two 3-point gaps fit exactly.
        let size = CGSize(width: 224, height: 108)
        for count in 1...6 {
            let history = HistoryRows(count: count, blackStarts: false)
            XCTAssertEqual(history.columns(in: size), [0..<history.turns, history.turns..<history.turns])
        }
        let history = HistoryRows(count: 7, blackStarts: false)
        XCTAssertEqual(history.columns(in: size), [0..<3, 3..<4])
        XCTAssertEqual(history.columns(in: CGSize(width: 224, height: 107)), [0..<2, 2..<4])
        XCTAssertEqual(history.columns(in: CGSize(width: 256, height: 145)), [0..<4, 4..<4])
        XCTAssertEqual(history.columns(in: CGSize(width: 180, height: 108)), [0..<4])
        XCTAssertEqual(history.columns(in: size), [0..<3, 3..<4])
    }

    func testLongHistoryGrowsBothColumnsInOneScrollDocument() {
        let history = HistoryRows(count: 4001, blackStarts: false)
        XCTAssertEqual(history.columns(in: CGSize(width: 256, height: 400)), [0..<1001, 1001..<2001])
        XCTAssertEqual(history.turn(for: 4001), 2000)
        XCTAssertNil(history.ply(turn: 2000, side: .black))
    }

    func testColumnOrderIncludingBlackStartsAndIncompleteTurns() {
        for black in [false, true] {
            for count in 0...100 {
                let layout = HistoryRows(count: count, blackStarts: black)
                var visited = [Int]()
                for column in layout.columns(in: CGSize(width: 224, height: 200)) {
                    for turn in column {
                        for side in [PieceColor.white, .black] {
                            guard let ply = layout.ply(turn: turn, side: side) else { continue }
                            XCTAssertEqual(layout.turn(for: ply), turn)
                            XCTAssertEqual(side == .black, ply.isMultiple(of: 2) != black)
                            visited.append(ply)
                        }
                    }
                }
                XCTAssertEqual(visited, (0..<count).map { $0 + 1 })
            }
        }
    }

    @MainActor
    func testClockAnnouncesLowTimeEvenWhileStopped() async {
        @MainActor func status(_ seconds: Double, running: Bool) -> String {
            TournamentFace(
                color: .white, title: "White", seconds: seconds,
                running: running, expired: seconds == 0
            ).status
        }
        XCTAssertEqual(status(10, running: true), "Running")
        XCTAssertEqual(status(9, running: true), "Running, low time")
        XCTAssertEqual(status(9, running: false), "Stopped, low time")
        XCTAssertEqual(status(0, running: false), "Out of time")
    }
}
#endif
