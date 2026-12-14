import XCTest
@testable import ChessCore

final class PGNImportTests: XCTestCase {
    func testImportsMainLineAndTags() throws {
        let pgn = """
        [Event "Friendly"]
        [White "Nate"]
        [Black "Epsilon"]
        [Result "*"]

        1. e4 e5 2. Nf3 Nc6 *
        """
        let imported = try PGNImporter.importGame(pgn)
        XCTAssertEqual(imported.headers["Event"], "Friendly")
        XCTAssertEqual(imported.headers["White"], "Nate")
        XCTAssertEqual(imported.game.sanMoves, ["e4", "e5", "Nf3", "Nc6"])
        XCTAssertEqual(imported.resultToken, "*")
    }

    func testIgnoresCommentsVariationsAndNags() throws {
        let pgn = """
        1. e4 {King's pawn} e5 (1... c5 2. Nf3) 2. Nf3 $1 Nc6 *
        """
        let imported = try PGNImporter.importGame(pgn)
        XCTAssertEqual(imported.game.sanMoves, ["e4", "e5", "Nf3", "Nc6"])
    }

    func testRejectsIllegalMove() {
        XCTAssertThrowsError(try PGNImporter.importGame("1. e5 *")) { error in
            XCTAssertEqual(error as? PGNImportError, .illegalMove("e5"))
        }
    }

    func testImportsFENStartingPosition() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "4k3/8/8/8/8/8/4P3/4K3 w - - 0 1"]
        [Result "*"]

        1. e4 *
        """
        let imported = try PGNImporter.importGame(pgn)
        XCTAssertEqual(imported.game.sanMoves, ["e4"])
    }
}
