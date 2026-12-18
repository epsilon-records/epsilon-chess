import XCTest
@testable import ChessCore

final class PGNResultTests: XCTestCase {
    func testScoreWithoutCauseEndsGameUntilUndo() throws {
        for score in ["1-0", "0-1", "1/2-1/2"] {
            var game = try PGNImporter.importGame("1. e4 e5 " + score).game
            XCTAssertEqual(game.result?.kind, "recorded")
            XCTAssertFalse(game.current.hasLegalMove)
            let live = try XCTUnwrap(Position(fen: game.current.fen))
            let move = try XCTUnwrap(live.legalMoves().first)
            XCTAssertFalse(game.play(move))
            let exported = game.exportPGN()
            XCTAssertFalse(exported.contains("EpsilonAdjudication"))
            XCTAssertTrue(exported.hasSuffix(score + "\n"))
            XCTAssertEqual(try PGNImporter.importGame(exported).game.result, game.result)
            game.undo()
            XCTAssertNil(game.result)
            XCTAssertEqual(game.sanMoves, ["e4", "e5"])
            XCTAssertTrue(game.play(move))
        }
    }

    func testNativeAdjudicationsRoundTrip() throws {
        for action in ["resign", "agree", "flag"] {
            var game = try PGNImporter.importGame("1. e4 *").game
            switch action {
            case "resign": game.resign(.white)
            case "agree": game.agreeDraw()
            default: game.flagFell(.black)
            }
            let reopened = try PGNImporter.importGame(game.exportPGN()).game
            XCTAssertEqual(reopened.adjudication, game.adjudication)
            XCTAssertEqual(reopened.result, game.result)
        }
        XCTAssertThrowsError(try PGNImporter.importGame("[EpsilonAdjudication \"drawAgreed\"]\n1. e4 1-0"))
        XCTAssertThrowsError(try PGNImporter.importGame("[Result \"bad\"]\n1. e4"))
        XCTAssertThrowsError(try PGNImporter.importGame("[Result \"1-0\"]\n[Result \"0-1\"]\n1. e4"))
        XCTAssertEqual(try PGNImporter.importGame("[Result \"1-0\"]\n1. e4").game.result?.winner, .white)
    }

    func testCommentsGlyphsAndNestedVariations() throws {
        let source = "{intro} 1.e4!$14 {[%csl Ge4]} (1.d4 (1.c4)) 1...e5 ;note\r\n2.Nf3?! $0 1-0"
        let game = try PGNImporter.importGame(source).game
        XCTAssertEqual(game.sanMoves, ["e4", "e5", "Nf3"])
        let pgn = game.exportPGN()
        for token in ["{intro}", "$1 ", "$14", "{[%csl Ge4]}", "{note}", "$6", "$0"] {
            XCTAssertTrue(pgn.contains(token), token)
        }
        XCTAssertEqual(try PGNImporter.importGame(pgn).game.pgnAnnotations, game.pgnAnnotations)
    }

    func testRestoreRejectsInvalidSavedAnnotations() throws {
        var game = try PGNImporter.importGame("1.e4 *").game
        game.restorePGNAnnotations([0: ["$1"], 1: ["{safe}", "{bad} 0-1 {x}", "$256", "$2"], 3: ["{absent}"]])
        XCTAssertEqual(game.pgnAnnotations, [1: ["{safe}", "$2"]])
        XCTAssertEqual(try PGNImporter.importGame(game.exportPGN()).game.sanMoves, ["e4"])
    }

    func testMoveNumbersFollowStartingColorAndFullMove() throws {
        for invalid in ["1.e4 1.d5", "1...e4", "1.e4 2...e5", "1.e4 e5 3.Nf3"] {
            XCTAssertThrowsError(try PGNImporter.importGame(invalid), invalid)
        }
        let standard = try PGNImporter.importGame("1.e4 1...d5 2. exd5 *")
        XCTAssertEqual(standard.game.sanMoves, ["e4", "d5", "exd5"])
        let black = "[FEN \"4k3/8/8/8/8/8/4P3/4K3 b - - 0 7\"]\n"
        XCTAssertThrowsError(try PGNImporter.importGame(black + "7.Kd7 *"))
        XCTAssertThrowsError(try PGNImporter.importGame(black + "1...Kd7 *"))
        let game = try PGNImporter.importGame(black + "7...Kd7 8.e4 *").game
        XCTAssertTrue(game.exportPGN().contains("7... Kd7 8. e4 *"))
        XCTAssertEqual(try PGNImporter.importGame(game.exportPGN()).game.current.fen, game.current.fen)
        let white = "[FEN \"4k3/8/8/8/8/8/4P3/4K3 w - - 0 12\"]\n"
        XCTAssertTrue(try PGNImporter.importGame(white + "12.e4 *").game.exportPGN().contains("12. e4 *"))
    }

    func testEnPassantMarkerRequiresActualEnPassant() throws {
        for invalid in ["1.e4 ep", "1.e4 e.p.", "1.e4e.p.", "1.e4 d5 2.exd5 ep"] {
            XCTAssertThrowsError(try PGNImporter.importGame(invalid), invalid)
        }
        let moves = "1.e4 a6 2.e5 d5 3.exd6"
        let unmarked = try PGNImporter.importGame(moves + " *").game
        for marker in [" ep", " e.p.", "e.p."] {
            let marked = try PGNImporter.importGame(moves + marker + " *").game
            XCTAssertEqual(marked.current.fen, unmarked.current.fen)
        }
        XCTAssertThrowsError(try PGNImporter.importGame(moves + " ep ep"))
    }

    func testClocksAreValidatedBeforeNativeDefaults() throws {
        let board = "4k3/8/8/8/8/8/4P3/4K3 w - - "
        for clocks in ["-1 1", "xx 1", "0 0", "1 -2", "0 +1", "65536 1", "0 65536", "0 1 extra"] {
            XCTAssertNil(Position(importFEN: board + clocks))
            XCTAssertThrowsError(try PGNImporter.importGame("[FEN \"\(board + clocks)\"]\n*"))
        }
        XCTAssertEqual(Position(importFEN: board + "0 1\n")?.fen, board + "0 1")
    }
}
