import XCTest
@testable import ChessCore

final class DrawTablebaseTests: XCTestCase {
    func testExactLocalTable() throws {
        func probe(_ fen: String) throws -> Bool? {
            DrawTablebase.local(try XCTUnwrap(Position(fen: fen)))
        }
        XCTAssertEqual(try probe("8/1B4k1/8/8/3K4/8/n7/8 w - - 0 1"), true)
        // ...Nc2# is available only on Black's turn. Same material, same squares.
        XCTAssertEqual(try probe("8/8/8/8/8/8/B7/K1k1n3 b - - 0 1"), false)
        XCTAssertEqual(try probe("8/8/8/8/8/8/B7/K1k1n3 w - - 0 1"), true)
        XCTAssertEqual(try probe("3N1K1k/7b/8/8/8/8/8/8 w - - 0 1"), false)
        XCTAssertNil(try probe("8/8/8/8/8/8/Q7/K1k5 b - - 0 1"))
        XCTAssertNil(try probe("8/8/8/8/8/8/B7/K1k1n3 b - - 150 1"))
        XCTAssertFalse(DrawTablebase.eligible(try XCTUnwrap(Position(fen: "4k3/8/8/8/8/8/8/4K2R w K - 0 1"))))
        XCTAssertFalse(DrawTablebase.eligible(.start))
    }

    func testOnlyExactRootDrawOnSuccess() {
        for category in ["win", "loss", "cursed-win", "blessed-loss", "unknown", "maybe-win", "draw"] {
            let json = Data(#"{"category":"\#(category)","moves":[{"category":"draw"}]}"#.utf8)
            XCTAssertEqual(DrawTablebase.confirmed(json, status: 200), category == "draw")
            XCTAssertFalse(DrawTablebase.confirmed(json, status: 429))
        }
        XCTAssertFalse(DrawTablebase.confirmed(Data(), status: 200))
    }
}
