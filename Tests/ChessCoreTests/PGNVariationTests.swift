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

    func testSiblingNestedVariationsReplayIndependently() {
        var game = GameRecord()
        let e4 = game.current.legalMoves().first { $0.uci == "e2e4" }!
        XCTAssertTrue(game.play(e4))

        let knight = PGNVariation(startingPly: 1, moves: ["g1f3"])
        let bishop = PGNVariation(startingPly: 1, moves: ["f1c4"])
        let sicilian = PGNVariation(
            startingPly: 1,
            moves: ["c7c5"],
            variations: [knight, bishop]
        )
        let pgn = game.exportPGN(variations: [sicilian])

        XCTAssertTrue(pgn.contains("(1... c5 (2. Nf3) (2. Bc4))"), pgn)
    }

    func testExportsVariationFromInitialPosition() {
        let game = GameRecord()
        let openingAlternative = PGNVariation(startingPly: 0, moves: ["d2d4"])
        let pgn = game.exportPGN(variations: [openingAlternative])

        XCTAssertTrue(pgn.contains("(1. d4)"), pgn)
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
