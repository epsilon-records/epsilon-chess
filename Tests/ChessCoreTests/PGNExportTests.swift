import XCTest
@testable import ChessCore

final class PGNExportTests: XCTestCase {
    func testExportsStandardMoveNumbersAndHeaders() {
        var game = GameRecord()
        for uci in ["e2e4", "e7e5", "g1f3", "b8c6"] {
            let move = game.current.legalMoves().first { $0.uci == uci }
            XCTAssertNotNil(move)
            XCTAssertTrue(game.play(move!))
        }

        let pgn = game.exportPGN(headers: ["White": "Nate", "Black": "Epsilon"])
        XCTAssertTrue(pgn.contains("[White \"Nate\"]"))
        XCTAssertTrue(pgn.contains("[Black \"Epsilon\"]"))
        XCTAssertTrue(pgn.contains("1. e4 e5 2. Nf3 Nc6 *"))
    }

    func testEscapesHeaderValues() {
        let pgn = GameRecord().exportPGN(headers: ["White": "A \"quoted\" name"])
        XCTAssertTrue(pgn.contains("[White \"A \\\"quoted\\\" name\"]"))
    }

    func testCompletedGameExportsResultToken() {
        var game = GameRecord()
        game.resign(.white)
        XCTAssertTrue(game.exportPGN().contains("[Result \"0-1\"]"))
        XCTAssertTrue(game.exportPGN().hasSuffix("0-1\n"))
    }
}
