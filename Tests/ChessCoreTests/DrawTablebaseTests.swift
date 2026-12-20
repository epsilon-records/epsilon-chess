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

    func testEveryDecisiveEntryUnderReflectionsAndColorSwap() throws {
        // Fathom output expressed as squares, independent of the packed Swift keys.
        // Each row gives the two kings, bishop, possible knights, and side to move.
        let rows: [(String, String, String, [String], PieceColor)] = [
            ("a1", "c1", "a2", ["e1", "a3", "e3", "b4", "d4"], .black),
            ("a1", "c1", "a2", ["c2"], .white),
            ("a1", "a3", "b1", ["c1", "d2", "d4", "a5", "c5"], .black),
            ("a1", "a3", "b1", ["b3"], .white),
            ("c2", "a1", "c1", ["a2"], .white),
            ("c2", "a1", "b2", ["a2"], .black),
            ("c2", "a1", "a3", ["a2"], .white)
        ]
        for (king, other, bishop, knights, turn) in rows {
            for knight in knights {
                let squares = try [king, other, bishop, knight].map { try XCTUnwrap(Sq.parse($0)) }
                for mask in [0, 7, 56, 63] {
                    for transpose in [false, true] {
                        for color in [PieceColor.white, .black] {
                            var draft = PositionDraft(.start)
                            draft.clear()
                            draft.turn = turn == .white ? color : color.opposite
                            let pieces = [Piece(.king, color), Piece(.king, color.opposite),
                                          Piece(.bishop, color), Piece(.knight, color.opposite)]
                            for (square, piece) in zip(squares, pieces) {
                                let s = square ^ mask
                                draft.place(piece, at: transpose ? Sq.file(s) * 8 + Sq.rank(s) : s)
                            }
                            let position = try XCTUnwrap(Position(fen: draft.fen))
                            if position.isCheckmate {
                                XCTAssertNil(DrawTablebase.local(position), draft.fen)
                            } else {
                                XCTAssertEqual(DrawTablebase.local(position), false, draft.fen)
                            }
                        }
                    }
                }
            }
        }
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
