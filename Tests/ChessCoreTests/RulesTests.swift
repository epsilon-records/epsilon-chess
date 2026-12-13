@testable import ChessCore
import XCTest

final class RulesTests: XCTestCase {
    private func perft(_ position: Position, _ depth: Int) -> Int {
        let moves = position.legalMoves()
        if depth == 1 { return moves.count }
        return moves.reduce(0) { $0 + perft(position.applying($1), depth - 1) }
    }

    private func position(_ fen: String) -> Position {
        guard let p = Position(fen: fen) else {
            XCTFail("Bad FEN: \(fen)")
            return .start
        }
        return p
    }

    // Reference counts from the Chess Programming Wiki "Perft Results" page.

    func testPerftStart() {
        let p = Position.start
        XCTAssertEqual(perft(p, 1), 20)
        XCTAssertEqual(perft(p, 2), 400)
        XCTAssertEqual(perft(p, 3), 8_902)
    }

    func testPerftKiwipete() {
        let p = position("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")
        XCTAssertEqual(perft(p, 1), 48)
        XCTAssertEqual(perft(p, 2), 2_039)
    }

    func testPerftPosition3() {
        let p = position("8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1")
        XCTAssertEqual(perft(p, 1), 14)
        XCTAssertEqual(perft(p, 2), 191)
        XCTAssertEqual(perft(p, 3), 2_812)
        XCTAssertEqual(perft(p, 4), 43_238)
    }

    func testPerftPosition4() {
        let p = position("r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1")
        XCTAssertEqual(perft(p, 1), 6)
        XCTAssertEqual(perft(p, 2), 264)
        XCTAssertEqual(perft(p, 3), 9_467)
    }

    func testPerftPosition5() {
        let p = position("rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8")
        XCTAssertEqual(perft(p, 1), 44)
        XCTAssertEqual(perft(p, 2), 1_486)
        XCTAssertEqual(perft(p, 3), 62_379)
    }

    func testFENRoundTrip() {
        let fen = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"
        XCTAssertEqual(position(fen).fen, fen)
        XCTAssertEqual(Position.start.fen, Position.startFEN)
    }

    func testSAN() {
        let p = Position.start
        XCTAssertEqual(p.san(Move(from: Sq.parse("g1")!, to: Sq.parse("f3")!)), "Nf3")
        XCTAssertEqual(p.san(Move(from: Sq.parse("e2")!, to: Sq.parse("e4")!)), "e4")
        let mate = position("6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1")
        XCTAssertEqual(mate.san(Move(from: Sq.parse("a1")!, to: Sq.parse("a8")!)), "Ra8#")
    }

    func testGameResults() {
        var game = GameRecord()
        for uci in ["f2f3", "e7e5", "g2g4", "d8h4"] {
            let from = Sq.parse(String(uci.prefix(2)))!
            let to = Sq.parse(String(uci.suffix(2)))!
            XCTAssertTrue(game.play(Move(from: from, to: to)), uci)
        }
        XCTAssertEqual(game.result, .checkmate(winner: .black))
        XCTAssertEqual(game.sanMoves.last, "Qh4#")

        let stalemate = GameRecord(start: position("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1"))
        XCTAssertEqual(stalemate.result, .stalemate)
    }

    func testStaticExchangeCountsPromotion() {
        // axb8=Q wins the rook (5) and turns a pawn into a queen (+8).
        let p = position("1r5k/P7/8/8/8/8/8/7K w - - 0 1")
        XCTAssertEqual(p.exchangeGain(at: Sq.parse("b8")!, by: .white), 1_300)
    }

    func testEnPassantNeedsAnEnemyPawnBehindTheTarget() {
        // The FEN claims d6, but d5 holds a knight: no en passant capture exists.
        let p = position("7k/8/8/3nP3/8/8/8/7K w - d6 0 1")
        XCTAssertFalse(p.legalMoves().contains { $0.isEnPassant })
        // A real en passant target still works.
        let q = position("7k/8/8/3pP3/8/8/8/7K w - d6 0 1")
        XCTAssertTrue(q.legalMoves().contains { $0.isEnPassant && $0.to == Sq.parse("d6")! })
    }

    func testRepetitionIgnoresUnusableEnPassantSquare() {
        var game = GameRecord()
        let line = ["e2e4", "g8f6", "g1f3", "f6g8", "f3g1", "g8f6", "g1f3", "f6g8", "f3g1"]
        for uci in line {
            XCTAssertTrue(game.play(Move(from: Sq.parse(String(uci.prefix(2)))!, to: Sq.parse(String(uci.suffix(2)))!)), uci)
        }
        XCTAssertEqual(game.result, .threefoldRepetition)
    }

    func testSameColouredBishopsAreADeadDraw() {
        XCTAssertTrue(position("7k/8/8/8/5b2/8/8/K1B5 w - - 0 1").hasInsufficientMaterial)
        // Opposite-coloured bishops are not automatically drawn.
        XCTAssertFalse(position("7k/8/8/8/4b3/8/8/K1B5 w - - 0 1").hasInsufficientMaterial)
    }

    func testHugeMoveCountersDoNotTrap() {
        let p = position("7k/8/8/8/8/8/P7/K7 b - - 9223372036854775807 9223372036854775807")
        XCTAssertFalse(p.legalMoves().isEmpty)
        let after = p.applying(p.legalMoves()[0])
        XCTAssertEqual(after.fullmoveNumber, Int.max)
        XCTAssertEqual(after.halfmoveClock, Int.max)
    }

    func testStaticExchange() {
        // Rook takes a knight defended by a pawn: wins 3, loses 5.
        let p = position("4k3/8/2p5/3n4/8/8/8/3RK3 w - - 0 1")
        XCTAssertEqual(p.exchangeGain(at: Sq.parse("d5")!, by: .white), -200)
        // Undefended knight.
        let q = position("4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1")
        XCTAssertEqual(q.exchangeGain(at: Sq.parse("d5")!, by: .white), 300)
    }
}
