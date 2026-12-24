import XCTest
@testable import ChessCore

final class ClockTests: XCTestCase {
    func testFlagFallLosesWhenOpponentCanMate() {
        var game = GameRecord()
        game.flagFell(.white)
        XCTAssertEqual(game.result?.kind, "timeForfeit")
        XCTAssertEqual(game.result?.winner, .black)
        XCTAssertEqual(game.result?.description, "White lost on time. Black wins.")
    }

    func testFlagFallDrawsWhenOpponentCannotMate() {
        // Black has only king and knight: a queen cannot help it mate.
        var game = GameRecord(start: Position(fen: "4k3/8/8/3n4/8/8/8/Q3K3 w - - 0 50")!)
        game.flagFell(.white)
        XCTAssertEqual(game.result?.kind, "timeoutWithInsufficientMaterial")
    }

    func testMatingMaterial() {
        let p = Position(fen: "4k3/8/8/3n4/8/8/4P3/4K3 w - - 0 1")!
        XCTAssertTrue(p.hasMatingMaterial(.white), "a pawn can promote")
        XCTAssertTrue(p.hasMatingMaterial(.black), "a pawn can block an escape square")
    }

    func testDirectionalAdjudicationThroughEngineAndPGN() throws {
        for (fen, canMate) in [
            ("k1n5/2K5/8/3N4/8/8/8/8 b - - 0 1", true),
            ("8/8/8/8/3n4/8/2k5/K1N5 w - - 0 1", true),
            ("k7/8/8/8/8/8/8/4K2R w - - 0 1", false),
            ("4k2r/8/8/8/8/8/8/K7 b - - 0 1", false),
        ] {
            let start = try XCTUnwrap(Position(fen: fen))
            let side = start.sideToMove
            XCTAssertEqual(start.hasMatingMaterial(side.opposite), canMate)
            for flag in [true, false] {
                var game = GameRecord(start: start)
                if flag { game.flagFell(side) } else { game.resign(side) }
                let result = try XCTUnwrap(game.result)
                let win = flag ? "timeForfeit" : "resignation"
                let draw = flag ? "timeoutWithInsufficientMaterial" : "resignationWithInsufficientMaterial"
                XCTAssertEqual(result.kind, canMate ? win : draw)
                XCTAssertEqual(result.winner, canMate ? side.opposite : nil)
                XCTAssertTrue(result.description.contains(canMate ? "wins" : "cannot checkmate"))
                let restored = try PGNImporter.importGame(game.exportPGN())
                XCTAssertEqual(restored.resultToken, canMate ? (side == .white ? "0-1" : "1-0") : "1/2-1/2")
                XCTAssertEqual(restored.game.adjudication, result)
                var reopened = restored.game
                reopened.undo()
                XCTAssertNil(reopened.result)
                XCTAssertEqual(reopened.current.fen, fen)
            }
        }
    }

    func testLabelsAndCategories() {
        XCTAssertEqual(TimeControl(minutes: 3, increment: 2).label, "3+2")
        XCTAssertEqual(TimeControl(minutes: 1).category, "Bullet")
        XCTAssertEqual(TimeControl(minutes: 3, increment: 2).category, "Blitz")
        XCTAssertEqual(TimeControl(minutes: 15, increment: 10).category, "Rapid")
        XCTAssertEqual(TimeControl(minutes: 30, increment: 20).category, "Classical")
    }

    func testCustomTimeControlValidationBoundaries() {
        XCTAssertEqual(TimeControl.validated(minutes: 0.1, increment: 0)?.minutes, 0.1)
        XCTAssertEqual(TimeControl.validated(minutes: 180, increment: 180)?.increment, 180)
        XCTAssertNil(TimeControl.validated(minutes: 0.099, increment: 0))
        XCTAssertNil(TimeControl.validated(minutes: 180.001, increment: 0))
        XCTAssertNil(TimeControl.validated(minutes: 5, increment: -0.001))
        XCTAssertNil(TimeControl.validated(minutes: 5, increment: 180.001))
        XCTAssertNil(TimeControl.validated(minutes: .nan, increment: 0))
        XCTAssertNil(TimeControl.validated(minutes: 5, increment: .infinity))
    }

    func testLearnedOpeningBookChoosesMostFrequentLegalMove() throws {
        let position = Position.start
        let e4 = position.legalMoves().first { $0.uci == "e2e4" }!
        let d4 = position.legalMoves().first { $0.uci == "d2d4" }!
        var book = LearnedOpeningBook()
        book.record(position: position, move: e4)
        book.record(position: position, move: d4)
        book.record(position: position, move: e4)
        XCTAssertEqual(book.bestMove(in: position)?.uci, "e2e4")
        XCTAssertEqual(book.learnedPositionCount, 1)
        XCTAssertEqual(book.learnedMoveCount, 3)

        let data = try JSONEncoder().encode(book)
        let restored = try JSONDecoder().decode(LearnedOpeningBook.self, from: data)
        XCTAssertEqual(restored.bestMove(in: position)?.uci, "e2e4")
        let sameOpeningPosition = Position(fen: Position.startFEN.replacingOccurrences(of: "0 1", with: "0 7"))!
        XCTAssertEqual(restored.bestMove(in: sameOpeningPosition)?.uci, "e2e4")
    }

    func testLearnedOpeningBookRejectsIllegalMovesAndLimitsLearningToOpening() {
        let position = Position.start
        var book = LearnedOpeningBook()
        book.record(position: position, move: Move(from: Sq.parse("a1")!, to: Sq.parse("a8")!))
        XCTAssertEqual(book.learnedMoveCount, 0)

        let latePosition = Position(fen: Position.startFEN.replacingOccurrences(of: "0 1", with: "0 21"))!
        let legalMove = latePosition.legalMoves().first!
        book.record(position: latePosition, move: legalMove)
        XCTAssertNil(book.bestMove(in: latePosition))
        XCTAssertEqual(book.learnedPositionCount, 0)
    }

    func testLearnedOpeningBookCanBeReset() {
        let position = Position.start
        let e4 = position.legalMoves().first { $0.uci == "e2e4" }!
        var book = LearnedOpeningBook()
        book.record(position: position, move: e4)
        book.reset()
        XCTAssertEqual(book.learnedPositionCount, 0)
        XCTAssertNil(book.bestMove(in: position))
    }

    func testEngineBudgetStaysInsideTheClock() {
        let blitz = TimeControl(minutes: 3, increment: 2)
        XCTAssertEqual(blitz.engineBudget(remaining: 180), 180.0 / 30 + 1.5, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(blitz.engineBudget(remaining: 3), 0.5)
        XCTAssertGreaterThan(blitz.engineBudget(remaining: 0.1), 0)
    }

    func testCustomFENPreservesAllSixFields() {
        let fen = "r3k2r/8/8/8/3pP3/8/8/R3K2R b KQkq e3 17 42"
        let position = Position(fen: fen)
        XCTAssertNotNil(position)
        XCTAssertEqual(position?.fen, fen)
        XCTAssertEqual(position?.sideToMove, .black)
        XCTAssertEqual(position?.halfmoveClock, 17)
        XCTAssertEqual(position?.fullmoveNumber, 42)
    }

    func testInvalidFENIsRejected() {
        XCTAssertNil(Position(fen: "not a FEN"))
        XCTAssertNil(Position(fen: "8/8/8/8/8/8/8/8 w - - 0 1"))
    }

    func testForkedAnalysisLineDoesNotChangeOriginalGame() {
        var original = GameRecord()
        for uci in ["e2e4", "e7e5", "g1f3"] {
            guard let move = original.current.legalMoves().first(where: { $0.uci == uci }) else {
                XCTFail("Expected legal move \(uci)")
                return
            }
            XCTAssertTrue(original.play(move))
        }
        let originalMoves = original.sanMoves
        var branch = original.fork(atPly: 1)!
        guard let continuation = branch.current.legalMoves().first(where: { $0.uci == "c7c5" }) else {
            XCTFail("Expected Sicilian continuation")
            return
        }
        XCTAssertTrue(branch.play(continuation))
        XCTAssertEqual(original.sanMoves, originalMoves)
        XCTAssertEqual(branch.sanMoves, ["e4", "c5"])
    }

    func testPGNExportIncludesMovesAndEscapedHeaders() {
        var game = GameRecord()
        for uci in ["e2e4", "e7e5", "g1f3", "b8c6"] {
            let move = game.current.legalMoves().first { $0.uci == uci }
            XCTAssertNotNil(move)
            XCTAssertTrue(game.play(move!))
        }
        let pgn = game.exportPGN(headers: ["White": "Nate", "Black": "Epsilon"])
        XCTAssertTrue(pgn.contains("[White \"Nate\"]"))
        XCTAssertTrue(pgn.contains("1. e4 e5 2. Nf3 Nc6 *"))
        let annotated = game.exportPGN(commentsByPly: [
            0: "Opening setup",
            2: "[%csl Ge4] [%cal Ge2e4]",
        ])
        XCTAssertTrue(annotated.contains("{Opening setup}"))
        XCTAssertTrue(annotated.contains("1. e4 e5 {[%csl Ge4] [%cal Ge2e4]} 2. Nf3 Nc6 *"))
        let escaped = GameRecord().exportPGN(headers: ["White": "A \"quoted\" name"])
        XCTAssertTrue(escaped.contains("[White \"A \\\"quoted\\\" name\"]"))
    }

    func testPGNExportIncludesTimeControlInStandardSeconds() {
        XCTAssertEqual(TimeControl(minutes: 5, increment: 3).pgnValue, "300+3")
        XCTAssertEqual(TimeControl(minutes: 0.5, increment: 0.5).pgnValue, "30+0.5")
    }

    func testPGNExportPreservesCustomFENStart() {
        let fen = "4k3/8/8/8/8/8/4P3/4K3 w - - 0 1"
        let game = GameRecord(start: Position(fen: fen)!)
        let pgn = game.exportPGN()
        XCTAssertTrue(pgn.contains("[SetUp \"1\"]"))
        XCTAssertTrue(pgn.contains("[FEN \"\(fen)\"]"))
        XCTAssertEqual(try? PGNImporter.importGame(pgn).game.start.fen, fen)
    }

    func testPGNExportOmitsSetupForStandardStart() {
        let pgn = GameRecord().exportPGN()
        XCTAssertFalse(pgn.contains("[SetUp "))
        XCTAssertFalse(pgn.contains("[FEN "))
    }

    func testPGNExportUsesAdjudicatedResult() {
        var game = GameRecord()
        game.resign(.white)
        XCTAssertTrue(game.exportPGN().contains("[Result \"0-1\"]"))
        XCTAssertTrue(game.exportPGN().hasSuffix("0-1\n"))
    }

    func testPGNImportReadsMainLineAndTags() throws {
        let pgn = """
            [Event "Friendly"]
            [White "Nate"]
            [Result "*"]

            1. e4 {King's pawn} e5 (1... c5) 2. Nf3 $1 Nc6 *
            """
        let imported = try PGNImporter.importGame(pgn)
        XCTAssertEqual(imported.headers["Event"], "Friendly")
        XCTAssertEqual(imported.headers["White"], "Nate")
        XCTAssertEqual(imported.game.sanMoves, ["e4", "e5", "Nf3", "Nc6"])
        XCTAssertEqual(imported.resultToken, "*")
    }

    func testPGNImportRejectsIllegalMoves() {
        XCTAssertThrowsError(try PGNImporter.importGame("1. e5 *")) { error in
            XCTAssertEqual(error as? PGNImportError, .illegalMove("e5"))
        }
    }

    func testPGNImportSupportsFENStart() throws {
        let pgn = """
            [FEN "4k3/8/8/8/8/8/4P3/4K3 w - - 0 1"]
            [Result "*"]

            1. e4 *
            """
        let imported = try PGNImporter.importGame(pgn)
        XCTAssertEqual(imported.game.sanMoves, ["e4"])
    }

}
