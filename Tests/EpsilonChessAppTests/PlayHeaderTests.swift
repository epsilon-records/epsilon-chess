#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class PlayHeaderTests: XCTestCase {
    @MainActor
    func testReviewNamesTheMoveJustPlayedAndKeepsProgressSeparate() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 *").game
        let model = GameModel(competitive: false, record: game)
        for (ply, expected) in [(0, "Starting position"), (1, "White’s move 1"), (2, "Black’s move 1")] {
            model.reviewMove(ply)
            XCTAssertEqual(model.status, expected)
        }
        XCTAssertEqual(HistoryRows.progressLabel(ply: 0, count: 1),
                       "Starting position, 0 of 1 ply. A ply is one move by one player.")
        XCTAssertEqual(HistoryRows.progressLabel(ply: 47, count: 48),
                       "Historical position, 47 of 48 plies. A ply is one move by one player.")
    }

    func testReviewUsesTheScoresheetNumberEvenWhenBlackStarts() {
        let history = HistoryRows(count: 48, blackStarts: true)
        XCTAssertEqual(history.reviewTitle(ply: 1, firstMove: 24), "Black’s move 24")
        XCTAssertEqual(history.reviewTitle(ply: 2, firstMove: 24), "White’s move 25")
    }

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
