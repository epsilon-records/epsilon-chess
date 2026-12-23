import XCTest
@testable import ChessCore

/// The rules and the procedure are tested in Rust (engine/tests). These check that the app
/// reaches the Rust engine correctly through the C interface.
final class EngineBridgeTests: XCTestCase {
    private let engine = ProcedureEngine(limits: .fixed(depth: 4))

    func testStartPosition() {
        let p = Position.start
        XCTAssertEqual(p.legalMoves().count, 20)
        XCTAssertEqual(p.sideToMove, .white)
        XCTAssertEqual(p.board[4], Piece(.king, .white))
        XCTAssertEqual(p.board[59], Piece(.queen, .black))
        XCTAssertFalse(engineVersion.isEmpty)
    }

    func testPositionExplanationFollowsDisplayedPly() throws {
        var game = GameRecord()
        let start = try XCTUnwrap(game.current.positionExplanation)
        XCTAssertTrue(start.contains("Neither side"))
        XCTAssertTrue(game.play(try XCTUnwrap(game.current.legalMoves().first { $0.uci == "g1f3" })))
        let moved = try XCTUnwrap(game.current.positionExplanation)
        XCTAssertTrue(moved.contains("White has the positional edge"))
        XCTAssertTrue(moved.contains("f3"))
        XCTAssertEqual(game.position(atPly: 0)?.positionExplanation, start)
        XCTAssertEqual(game.position(atPly: 1)?.positionExplanation, moved)
        game.undo()
        XCTAssertEqual(game.current.positionExplanation, start)
        game.agreeDraw()
        XCTAssertNil(game.current.positionExplanation)
    }

    func testDrawClaimsRoundTripWithoutPlayingTheIntention() throws {
        var game = try PGNImporter.importGame("1. Nf3 Nf6 2. Ng1 Ng8 3. Nf3 Nf6 4. Ng1 *").game
        let intended = try XCTUnwrap(game.drawClaims.first)
        XCTAssertEqual(intended.uci, "f6g8")
        let fen = game.current.fen
        XCTAssertTrue(game.claimDraw(intended))
        XCTAssertEqual(game.current.fen, fen)
        XCTAssertEqual(game.result?.kind, "threefoldRepetition")
        XCTAssertEqual(game.moves.count, 7)
        XCTAssertTrue(game.drawClaims.isEmpty)
        let pgn = game.exportPGN()
        let reopened = try PGNImporter.importGame(pgn)
        XCTAssertEqual(reopened.resultToken, "1/2-1/2")
        XCTAssertEqual(reopened.game.acceptedClaim, intended)
        XCTAssertEqual(reopened.game.moves, game.moves)
        XCTAssertThrowsError(try PGNImporter.importGame(pgn.replacingOccurrences(of: "f6g8", with: "f6h5")))
        XCTAssertThrowsError(try PGNImporter.importGame(pgn.replacingOccurrences(of: "1/2-1/2", with: "*")))
        game.undo()
        XCTAssertNil(game.result)
        XCTAssertNil(game.acceptedClaim)
        XCTAssertFalse(game.exportPGN().contains("EpsilonDrawClaim"))
        XCTAssertTrue(game.play(try XCTUnwrap(game.current.legalMoves().first { $0.uci == "f6g8" })))
        XCTAssertFalse(game.claimDraw(intended))
        let current = try XCTUnwrap(game.drawClaims.first { $0.uci == nil })
        XCTAssertTrue(game.claimDraw(current))
        XCTAssertEqual(try PGNImporter.importGame(game.exportPGN()).game.acceptedClaim, current)
        let branch = try XCTUnwrap(game.fork(atPly: 8))
        XCTAssertNil(branch.result)
        XCTAssertTrue(branch.drawClaims.contains(current))
    }

    func testFiftyMoveClaimFromFENAndAutomaticReplay() throws {
        let start = try XCTUnwrap(Position(fen: "7k/8/8/8/8/8/R7/K7 w - - 99 50"))
        var game = GameRecord(start: start)
        let intended = try XCTUnwrap(game.drawClaims.first { $0.uci == "a2a3" })
        XCTAssertTrue(game.claimDraw(intended))
        XCTAssertEqual(try PGNImporter.importGame(game.exportPGN()).game.result?.kind, "fiftyMoveRule")
        game.undo()
        XCTAssertTrue(game.play(try XCTUnwrap(game.current.legalMoves().first { $0.uci == "a2a3" })))
        XCTAssertNil(game.result)
        XCTAssertTrue(game.claimDraw(try XCTUnwrap(game.drawClaims.first { $0.uci == nil })))
        XCTAssertEqual(try PGNImporter.importGame(game.exportPGN()).game.result, game.result)

        let repeated = String(repeating: "Nf3 Nf6 Ng1 Ng8 ", count: 4)
        let automatic = try PGNImporter.importGame(repeated + "1/2-1/2").game
        XCTAssertEqual(automatic.result?.kind, "fivefoldRepetition")
        XCTAssertNil(automatic.adjudication)
        XCTAssertThrowsError(try PGNImporter.importGame(repeated + "e4 *"))
    }

    func testRejectsBadFEN() {
        XCTAssertNil(Position(fen: "not a position"))
    }

    func testFENRoundTripPreservesSideRightsEnPassantAndCounters() throws {
        let fen = "r3k2r/8/8/8/3pP3/8/8/R3K2R b KQkq e3 17 42"
        let position = try XCTUnwrap(Position(fen: fen))
        XCTAssertEqual(position.fen, fen)
        XCTAssertEqual(position.sideToMove, .black)
        XCTAssertEqual(position.halfmoveClock, 17)
        XCTAssertEqual(position.fullmoveNumber, 42)
        XCTAssertTrue(position.legalMoves().contains { $0.uci == "d4e3" })
        let game = GameRecord(start: position)
        XCTAssertEqual(game.current.fen, fen)
    }

    func testHistoricalPositionsPreserveCustomFENStart() {
        let start = Position(fen: "4k3/8/8/8/8/8/4P3/4K3 w - - 0 1")!
        var game = GameRecord(start: start)
        XCTAssertEqual(game.position(atPly: 0)?.fen, start.fen)
        let move = game.current.legalMoves().first { $0.uci == "e2e4" }!
        XCTAssertTrue(game.play(move))
        XCTAssertEqual(game.position(atPly: 0)?.fen, start.fen)
        XCTAssertEqual(game.position(atPly: 1)?.sideToMove, .black)
        XCTAssertNil(game.position(atPly: 2))
        XCTAssertEqual(game.start.fen, start.fen)
        XCTAssertEqual(game.current.sideToMove, .black, "replay must not mutate the live record")
    }

    func testPlayUndoAndNotation() {
        var game = GameRecord()
        let e4 = game.current.legalMoves().first { $0.uci == "e2e4" }!
        XCTAssertTrue(game.play(e4))
        XCTAssertEqual(game.sanMoves, ["e4"])
        XCTAssertEqual(game.current.sideToMove, .black)
        XCTAssertFalse(game.play(e4), "an illegal move is refused")
        game.undo()
        XCTAssertTrue(game.moves.isEmpty)
        XCTAssertEqual(game.current, Position.start)
    }

    func testFoolsMate() {
        var game = GameRecord()
        for uci in ["f2f3", "e7e5", "g2g4", "d8h4"] {
            XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == uci }!), uci)
        }
        XCTAssertEqual(game.result?.kind, "checkmate")
        XCTAssertEqual(game.result?.winner, .black)
        XCTAssertEqual(game.sanMoves.last, "Qh4#")
        XCTAssertTrue(game.current.legalMoves().isEmpty)
    }

    func testResignAndAgreedDraw() {
        var game = GameRecord()
        game.resign(.white)
        XCTAssertEqual(game.result?.description, "White resigns. Black wins.")
        XCTAssertNotNil(game.adjudication)
        game.undo()
        XCTAssertNil(game.result)
        game.agreeDraw()
        XCTAssertEqual(game.result?.kind, "drawAgreed")
    }

    func testPromotionFlagsAndCastling() {
        let p = Position(fen: "4k3/1P6/8/8/8/8/8/R3K2R w KQ - 0 1")!
        let promotions = p.legalMoves().filter { $0.from == Sq.parse("b7") && $0.to == Sq.parse("b8") }
        XCTAssertEqual(Set(promotions.compactMap(\.promotion)), [.queen, .rook, .bishop, .knight])
        let castles = p.legalMoves().filter(\.isCastle)
        XCTAssertEqual(castles.count, 2)
        XCTAssertEqual(p.san(castles.first { $0.to == Sq.parse("g1") }!), "O-O")
    }

    func testDecisionWithExplanation() {
        let d = engine.decide(Position(fen: "5r1k/6pp/7N/3Q4/8/8/8/6K1 w - - 0 1")!)
        XCTAssertEqual(d?.san, "Qg8+")
        XCTAssertEqual(d?.source, .checkmate)
        XCTAssertEqual(d?.line, "Qg8+ Rxg8 Nf7#")
        XCTAssertEqual(d?.evaluation, "mate in 2")
        XCTAssertEqual(d?.notes.map(\.step), ProcedureStep.allCases)
    }

    func testGameAnalysisEvaluationsUseIndependentHistoricalPositions() {
        var game = GameRecord()
        for uci in ["e2e4", "e7e5", "g1f3", "b8c6"] {
            XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == uci }!), uci)
        }
        let originalMoves = game.moves.map(\.uci)
        let historical = (0...game.moves.count).compactMap { game.position(atPly: $0) }
        XCTAssertEqual(historical.count, game.moves.count + 1)
        let analysisEngine = ProcedureEngine(limits: .fixed(depth: 3))
        for position in historical where !position.legalMoves().isEmpty {
            XCTAssertNotNil(analysisEngine.decide(position)?.evaluation)
        }
        XCTAssertEqual(game.moves.map(\.uci), originalMoves, "analysis must not mutate the source game")
        XCTAssertEqual(game.current.fen, historical.last?.fen)
    }

    func testDecisionUsesTheGameHistory() {
        // The engine gets the moves played, not only the current position.
        var game = GameRecord()
        for uci in ["g1f3", "g8f6", "f3g1", "f6g8"] {
            XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == uci }!), uci)
        }
        XCTAssertTrue(game.current.command.contains("moves g1f3 g8f6 f3g1 f6g8"))
        XCTAssertNotNil(engine.decide(game.current))
    }

    func testDrawOffers() {
        let losing = Position(fen: "4k3/8/8/8/8/8/8/3QK3 w - - 0 40")!
        XCTAssertTrue(ProcedureEngine(limits: .fixed(depth: 3)).acceptsDraw(in: losing, as: .black))
        let winning = Position(fen: "3qk3/8/8/8/8/8/8/4K3 w - - 0 40")!
        XCTAssertFalse(ProcedureEngine(limits: .fixed(depth: 3)).acceptsDraw(in: winning, as: .black))
    }

    func testForkPreservesHistoryAndIsIndependent() throws {
        var game = GameRecord()
        for uci in ["e2e4", "e7e5", "g1f3", "b8c6", "f1c4"] {
            XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == uci }!), uci)
        }
        let fork = try XCTUnwrap(game.fork(atPly: 5))
        XCTAssertEqual(fork.moves.map(\.uci), game.moves.map(\.uci))
        XCTAssertEqual(fork.opening, game.opening)
        XCTAssertTrue(fork.play(fork.current.legalMoves().first { $0.uci == "g8f6" }!))
        XCTAssertEqual(game.moves.count, 5, "exploration must not mutate the source game")
        XCTAssertNil(game.fork(atPly: 6))
    }

    func testOpeningBookAndNames() {
        let book = ProcedureEngine(limits: SearchLimits(maxDepth: 2, timeLimit: nil, useBook: true))
        XCTAssertEqual(book.decide(.start)?.source, .book)
        XCTAssertNotEqual(ProcedureEngine(limits: .fixed(depth: 2)).decide(.start)?.source, .book)

        var game = GameRecord()
        XCTAssertNil(game.opening)
        for uci in ["e2e4", "e7e5", "g1f3", "b8c6", "f1c4"] {
            XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == uci }!), uci)
        }
        XCTAssertEqual(game.opening?.eco, "C50")
        XCTAssertTrue(game.opening?.name.hasPrefix("Italian Game") ?? false)
    }

    func testPGNExportsValidatedAlternativeVariations() {
        var game = GameRecord()
        for uci in ["e2e4", "e7e5"] {
            XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == uci }!))
        }
        let pgn = game.exportPGN(variations: [
            PGNVariation(startingPly: 0, moves: ["d2d4", "d7d5"]),
            PGNVariation(startingPly: 1, moves: ["c7c5"]),
            PGNVariation(startingPly: 2, moves: ["g1f3", "b8c6"]),
            PGNVariation(startingPly: 0, moves: ["e2e5"]),
        ])
        XCTAssertTrue(pgn.contains("1. e4 (1. d4 d5) e5 (1... c5)"), pgn)
        XCTAssertTrue(pgn.contains("(2. Nf3 Nc6)"), pgn)
        XCTAssertFalse(pgn.contains("e2e5"), pgn)
    }

    func testPGNVariationUsesCustomFENAndBlackToMove() throws {
        let start = Position(fen: "4k3/8/8/8/8/8/4P3/4K3 b - - 0 7")!
        let game = GameRecord(start: start)
        let blackMove = try XCTUnwrap(start.legalMoves().first)
        let pgn = game.exportPGN(variations: [
            PGNVariation(startingPly: 0, moves: [blackMove.uci])
        ])
        XCTAssertTrue(pgn.contains("[SetUp \"1\"]"), pgn)
        XCTAssertTrue(pgn.contains("[FEN \"\(start.fen)\"]"), pgn)
        let expectedVariation = "(7... " + start.san(blackMove) + ")"
        XCTAssertTrue(pgn.contains(expectedVariation), pgn)
    }

    func testPlayingStyleProfilesAreExplicitAndBalancedByDefault() {
        XCTAssertEqual(SearchLimits.fixed(depth: 4).playingStyle, .balanced)
        XCTAssertEqual(EnginePlayingStyle.allCases.count, 4)
        XCTAssertTrue(EnginePlayingStyle.beginnerFriendly.explanation.contains("not a calibrated rating"))
    }

}
