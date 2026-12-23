import XCTest
@testable import ChessCore

final class PGNVariationTests: XCTestCase {
    func testExportsNestedVariationsAtTheirExactBranchPositions() {
        var game = GameRecord()
        for uci in ["e2e4", "e7e5"] {
            let move = game.current.legalMoves().first { $0.uci == uci }!
            XCTAssertTrue(game.play(move))
        }

        // The first alternative branches after 1.e4 with 1...c5. Its child
        // branches after ...c5 and adds 2.Nf3 from that resulting position.
        let nested = PGNVariation(startingPly: 1, moves: ["g1f3"])
        let sicilian = PGNVariation(startingPly: 1, moves: ["c7c5"], variations: [nested])
        let pgn = game.exportPGN(variations: [sicilian])

        XCTAssertTrue(pgn.contains("1. e4 e5 (1... c5 (2. Nf3))"), pgn)
    }

    func testNestedVariationsUseExactPositionsAndReplaySiblingsIndependently() {
        var game = GameRecord()
        let e4 = game.current.legalMoves().first { $0.uci == "e2e4" }!
        XCTAssertTrue(game.play(e4))

        let alternativeToC5 = PGNVariation(startingPly: 0, moves: ["e7e6"])
        let bishop = PGNVariation(startingPly: 1, moves: ["f1c4"])
        let pawn = PGNVariation(startingPly: 1, moves: ["d2d4"])
        let continuation = PGNVariation(startingPly: 2, moves: ["b8c6"])
        let sicilian = PGNVariation(
            startingPly: 1,
            moves: ["c7c5", "g1f3"],
            variations: [alternativeToC5, bishop, pawn, continuation]
        )
        let pgn = game.exportPGN(variations: [sicilian])

        XCTAssertTrue(
            pgn.contains("(1... c5 (1... e6) 2. Nf3 (2. Bc4) (2. d4) (2... Nc6))"),
            pgn
        )
    }

    func testExportsVariationFromInitialPosition() {
        let game = GameRecord()
        let openingAlternative = PGNVariation(startingPly: 0, moves: ["d2d4"])
        let pgn = game.exportPGN(variations: [openingAlternative])

        XCTAssertTrue(pgn.contains("(1. d4)"), pgn)
    }

    func testRookAlternativeContinuesNumberingPastFENLimit() throws {
        let start = try XCTUnwrap(Position(importFEN: "6k1/8/8/8/8/8/8/R6K w - - 1 65535"))
        let game = GameRecord(start: start)
        let line = PGNVariation(startingPly: 0, moves: ["a1a2", "g8f8", "a2a3"])
        let pgn = game.exportPGN(variations: [line])
        XCTAssertTrue(pgn.contains("(65535. Ra2 Kf8 65536. Ra3)"), pgn)
    }

    func testNestedBlackStartUsesAbsolutePlyAtOrdinaryAndMaximumCounters() throws {
        for number in [7, 65535] {
            let start = try XCTUnwrap(Position(importFEN: "7k/8/8/8/8/8/8/R6K b - - 0 \(number)"))
            let continuation = PGNVariation(startingPly: 1, moves: ["a2a3"])
            let alternative = PGNVariation(startingPly: 2, moves: ["g8f8"], variations: [continuation])
            let line = PGNVariation(startingPly: 0, moves: ["h8g8", "a1a2", "g8h8"], variations: [alternative])
            let pgn = GameRecord(start: start).exportPGN(variations: [line])
            XCTAssertTrue(
                pgn.contains("(\(number)... Kg8 \(number + 1). Ra2 Kh8 (\(number + 1)... Kf8 (\(number + 2). Ra3)))"),
                pgn)
        }
    }

    func testBranchAfterSaturationKeepsMainLineNumbering() throws {
        let start = try XCTUnwrap(Position(importFEN: "6k1/8/8/8/8/8/8/R6K w - - 1 65535"))
        var game = GameRecord(start: start)
        for uci in ["a1a2", "g8f8", "a2a4"] {
            let move = try XCTUnwrap(game.current.legalMoves().first { $0.uci == uci })
            XCTAssertTrue(game.play(move))
        }
        let reply = PGNVariation(startingPly: 1, moves: ["f8e8"])
        let alternative = PGNVariation(startingPly: 2, moves: ["a2a3"], variations: [reply])
        let pgn = game.exportPGN(variations: [alternative])
        XCTAssertTrue(pgn.contains("65535. Ra2 Kf8 65536. Ra4 (65536. Ra3 (65536... Ke8))"), pgn)
        XCTAssertEqual(game.current.fullmoveNumber, 65535)
    }

    func testInvalidNestedVariationIsOmittedWithoutDroppingParentLine() {
        var game = GameRecord()
        let e4 = game.current.legalMoves().first { $0.uci == "e2e4" }!
        XCTAssertTrue(game.play(e4))

        let invalidChild = PGNVariation(startingPly: 1, moves: ["a1a8"])
        let parent = PGNVariation(startingPly: 1, moves: ["c7c5"], variations: [invalidChild])
        let pgn = game.exportPGN(variations: [parent])

        XCTAssertTrue(pgn.contains("(1... c5)"), pgn)
        XCTAssertFalse(pgn.contains("a1a8"), pgn)
    }
}
