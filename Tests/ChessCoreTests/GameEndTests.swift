import XCTest
@testable import ChessCore

final class GameEndTests: XCTestCase {
    func testResignationEndsTheGameAndCanBeTakenBack() {
        var game = GameRecord()
        XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == "e2e4" }!))
        game.resign(.black)
        XCTAssertEqual(game.result, .resignation(winner: .white))
        XCTAssertEqual(game.result?.description, "Black resigns. White wins.")
        XCTAssertFalse(game.play(game.current.legalMoves().first!), "no moves after a resignation")
        game.undo()
        XCTAssertNil(game.result)
        XCTAssertEqual(game.moves.count, 1, "undo takes back the resignation, not the move")
    }

    func testAgreedDraw() {
        var game = GameRecord()
        game.agreeDraw()
        XCTAssertEqual(game.result, .drawAgreed)
        game.resign(.white)
        XCTAssertEqual(game.result, .drawAgreed, "a finished game cannot be resigned")
    }

    private let engine = ProcedureEngine(limits: .fixed(depth: 3))

    func testEngineAcceptsDrawWhenLosing() {
        // Black (the engine) has a bare king against king and queen.
        let p = Position(fen: "4k3/8/8/8/8/8/8/3QK3 w - - 0 40")!
        XCTAssertTrue(engine.acceptsDraw(in: p, as: .black))
    }

    func testEngineDeclinesDrawWhenWinning() {
        let p = Position(fen: "3qk3/8/8/8/8/8/8/4K3 w - - 0 40")!
        XCTAssertFalse(engine.acceptsDraw(in: p, as: .black))
    }

    func testEngineDeclinesEarlyDrawInLevelPosition() {
        let p = Position.start.applying(Position.start.legalMoves().first { $0.uci == "e2e4" }!)
        XCTAssertFalse(engine.acceptsDraw(in: p, as: .white))
    }
}
