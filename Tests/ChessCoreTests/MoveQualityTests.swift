import XCTest
@testable import ChessCore

final class MoveQualityTests: XCTestCase {
    func testRewindAndReplayRejectLateResults() {
        var history = QualityHistory()
        let first = history.begin(1)
        let stale = history.begin(2)
        let book = MoveQuality(label: "Book", loss: nil)
        history.finish(book, ply: 1, ticket: first)
        XCTAssertNil(history.results[2])
        history.rewind(to: 1)
        let replay = history.begin(2)
        history.finish(book, ply: 2, ticket: stale)
        XCTAssertNil(history.results[2])
        history.finish(MoveQuality(label: "Best", loss: 0), ply: 2, ticket: replay)
        XCTAssertEqual(history.results[2]?.symbol, "★")
        XCTAssertEqual(history.results[1], book)
        history.rewind(to: 0)
        XCTAssertTrue(history.results.isEmpty)
    }

    func testDisableRejectsOutstandingWorkButKeepsCompletedHistory() {
        var history = QualityHistory()
        let first = history.begin(1)
        let second = history.begin(2)
        let book = MoveQuality(label: "Book", loss: nil)
        history.finish(book, ply: 1, ticket: first)
        history.cancelPending()
        history.finish(book, ply: 2, ticket: second)
        XCTAssertEqual(history.results, [1: book])
    }

    func testCompetitionGate() {
        XCTAssertFalse(QualityHistory.permitted(enabled: true, competitive: true, postGameReview: false))
        XCTAssertTrue(QualityHistory.permitted(enabled: true, competitive: true, postGameReview: true))
        XCTAssertFalse(QualityHistory.permitted(enabled: false, competitive: false, postGameReview: true))
        XCTAssertTrue(QualityHistory.permitted(enabled: true, competitive: false, postGameReview: false))
    }

    func testBadgeStaysInsideSquare() {
        for cell: CGFloat in [24, 40, 60, 120] {
            let diameter = MoveQuality.diameter(cell: cell)
            XCTAssertLessThanOrEqual(diameter, cell / 2)
            XCTAssertGreaterThanOrEqual(diameter, cell / 3)
        }
    }
}
