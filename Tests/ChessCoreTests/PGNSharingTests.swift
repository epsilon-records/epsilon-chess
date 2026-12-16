import XCTest
@testable import ChessCore

final class PGNSharingTests: XCTestCase {
    func testSharedReplayPGNRoundTripsWithoutPlayerAccountData() throws {
        var game = GameRecord()
        for uci in ["e2e4", "e7e5", "g1f3", "b8c6", "f1b5"] {
            let move = try XCTUnwrap(game.current.legalMoves().first { $0.uci == uci })
            XCTAssertTrue(game.play(move))
        }

        let pgn = game.exportPGN(headers: ["White": "White", "Black": "Black", "Annotator": "Epsilon Chess"])
        let imported = try PGNImporter.importGame(pgn)

        XCTAssertEqual(imported.game.start.fen, game.start.fen)
        XCTAssertEqual(imported.game.sanMoves, game.sanMoves)
        XCTAssertEqual(imported.game.current.fen, game.current.fen)
        XCTAssertFalse(pgn.contains("email"))
        XCTAssertFalse(pgn.contains("accountId"))
    }

    func testSharedCustomPositionRetainsFENInPGN() throws {
        let start = Position(fen: "rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2")
        let game = try XCTUnwrap(start).let { GameRecord(start: $0) }
        let pgn = game.exportPGN()
        let imported = try PGNImporter.importGame(pgn)

        XCTAssertEqual(imported.game.start.fen, game.start.fen)
        XCTAssertTrue(pgn.contains("[SetUp \"1\"]"))
        XCTAssertTrue(pgn.contains("[FEN \"rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2\"]"))
    }
}
