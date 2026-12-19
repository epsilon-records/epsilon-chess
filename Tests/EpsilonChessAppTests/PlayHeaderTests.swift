#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class PlayHeaderTests: XCTestCase {
    func testSameNotationIsDistinguishableWhenNavigatingByVoiceOver() {
        XCTAssertEqual(HistoryRows.spokenMove(number: 3, side: .white, san: "Nxe5", quality: nil),
                       "Move 3, White, Nxe5")
        XCTAssertEqual(HistoryRows.spokenMove(number: 3, side: .black, san: "Nxe5", quality: nil),
                       "Move 3, Black, Nxe5")
    }

    func testTwoTurnsPerRowIncludingBlackStartsAndIncompleteTurns() {
        for black in [false, true] {
            for count in 0...100 {
                let layout = HistoryRows(count: count, blackStarts: black)
                var visited = [Int]()
                for row in 0..<layout.rows {
                    for turn in [2 * row, 2 * row + 1] {
                        for side in [PieceColor.white, .black] {
                            guard let ply = layout.ply(turn: turn, side: side) else { continue }
                            XCTAssertEqual(layout.row(for: ply), row)
                            XCTAssertEqual(side == .black, ply.isMultiple(of: 2) != black)
                            visited.append(ply)
                        }
                    }
                }
                XCTAssertEqual(visited, (0..<count).map { $0 + 1 })
            }
        }
        XCTAssertEqual(HistoryRows(count: 80, blackStarts: false).rows, 20)
    }

    @MainActor
    func testClockAnnouncesLowTimeEvenWhileStopped() async {
        @MainActor func status(_ seconds: Double, running: Bool) -> String {
            TournamentFace(color: .white, title: "White", seconds: seconds,
                           running: running, expired: seconds == 0).status
        }
        XCTAssertEqual(status(10, running: true), "Running")
        XCTAssertEqual(status(9, running: true), "Running, low time")
        XCTAssertEqual(status(9, running: false), "Stopped, low time")
        XCTAssertEqual(status(0, running: false), "Out of time")
    }
}
#endif
