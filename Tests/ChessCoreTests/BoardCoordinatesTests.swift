import XCTest
@testable import ChessCore

final class BoardCoordinatesTests: XCTestCase {
    func testEverySquareRoundTripsInBothPerspectives() throws {
        for whiteAtBottom in [true, false] {
            for square in 0..<64 {
                let display = try XCTUnwrap(
                    BoardCoordinates.displayPosition(for: square, whiteAtBottom: whiteAtBottom)
                )
                XCTAssertEqual(
                    BoardCoordinates.square(
                        row: display.row,
                        column: display.column,
                        whiteAtBottom: whiteAtBottom
                    ),
                    square
                )
            }
        }
    }

    func testTopLeftAndBottomRightCornersForBothPerspectives() {
        XCTAssertEqual(BoardCoordinates.square(row: 0, column: 0, whiteAtBottom: true), 56)  // a8
        XCTAssertEqual(BoardCoordinates.square(row: 7, column: 7, whiteAtBottom: true), 7)  // h1
        XCTAssertEqual(BoardCoordinates.square(row: 0, column: 0, whiteAtBottom: false), 7)  // h1
        XCTAssertEqual(BoardCoordinates.square(row: 7, column: 7, whiteAtBottom: false), 56)  // a8
    }

    func testInvalidCoordinatesReturnNil() {
        XCTAssertNil(BoardCoordinates.square(row: -1, column: 0, whiteAtBottom: true))
        XCTAssertNil(BoardCoordinates.square(row: 0, column: 8, whiteAtBottom: true))
        XCTAssertNil(BoardCoordinates.displayPosition(for: -1, whiteAtBottom: true))
        XCTAssertNil(BoardCoordinates.displayPosition(for: 64, whiteAtBottom: false))
    }
}
