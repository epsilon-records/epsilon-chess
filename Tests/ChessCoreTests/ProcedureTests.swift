@testable import ChessCore
import XCTest

final class ProcedureTests: XCTestCase {
    /// Fixed depth, so results do not depend on the speed of the machine running the tests.
    private let engine = ProcedureEngine(limits: .fixed(depth: 4))

    private func decide(_ fen: String, file: StaticString = #filePath, line: UInt = #line) -> Decision? {
        guard let p = Position(fen: fen) else {
            XCTFail("Bad FEN", file: file, line: line)
            return nil
        }
        let d = engine.decide(p)
        XCTAssertNotNil(d, file: file, line: line)
        return d
    }

    func testPlaysMateInOne() {
        let d = decide("6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1")
        XCTAssertEqual(d?.san, "Ra8#")
        XCTAssertEqual(d?.source, .checkmate)
    }

    func testFindsKnightFork() {
        // Nc7+ forks the king on e8 and the rook on a8.
        let d = decide("r3k3/8/8/3N4/8/8/8/4K3 w - - 0 1")
        XCTAssertEqual(d?.san, "Nc7+")
        XCTAssertEqual(d?.source, .fork)
    }

    func testTakesUndefendedMaterial() {
        let d = decide("4k3/8/8/3r4/8/8/8/3QK3 w - - 0 1")
        XCTAssertEqual(d?.san, "Qxd5")
    }

    func testUsesLeastValuableUnit() {
        // Both the e4 pawn and the queen can take the knight on d5: the pawn should.
        let d = decide("4k3/8/8/3n4/4P3/8/8/3QK3 w - - 0 1")
        XCTAssertEqual(d?.san, "exd5")
    }

    func testVerificationAvoidsHangingTheQueen() {
        // The c5 pawn covers b4 and d4; whatever the queen does, it must not be left en prise.
        guard let p = Position(fen: "4k3/8/8/2p5/8/8/8/3QK3 w - - 0 1"), let d = engine.decide(p) else {
            return XCTFail("No decision")
        }
        let after = p.applying(d.move)
        XCTAssertTrue(after.threats(against: .white).isEmpty, "\(d.san) leaves material en prise")
    }

    func testDefendsAttackedPiece() {
        // The black pawn on e5 attacks the white knight on d4; White must deal with it.
        guard let p = Position(fen: "4k3/8/8/4p3/3N4/8/8/4K3 w - - 0 1"), let d = engine.decide(p) else {
            return XCTFail("No decision")
        }
        let after = p.applying(d.move)
        XCTAssertTrue(after.threats(against: .white).isEmpty, "\(d.san) leaves the knight en prise")
    }

    func testAvoidsStalematingAWonEnding() {
        // c8=Q stalemates Black; c8=R keeps a won rook ending.
        guard let p = Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"), let d = engine.decide(p) else {
            return XCTFail("No decision")
        }
        XCTAssertTrue(p.applying(d.move).hasLegalMove, "\(d.san) stalemates")
        XCTAssertNotEqual(d.source, .stalemate)
    }

    func testIgnoresForkWhenForkerCanBeTaken() {
        // d5+ hits the king and the rook, but Kxd5 simply removes the pawn.
        let d = decide("8/8/2r1k3/8/3P4/8/8/7K w - - 0 1")
        XCTAssertNotEqual(d?.san, "d5+")
    }

    func testVerificationSeesEnPassant() {
        // After e4, Black wins the pawn with dxe3 en passant.
        guard let p = Position(fen: "4k3/8/8/8/3p4/8/4P3/4K3 w - - 0 1") else { return XCTFail("Bad FEN") }
        let e4 = Move(from: Sq.parse("e2")!, to: Sq.parse("e4")!)
        let candidate = engine.analyse(e4, in: p)
        XCTAssertEqual(candidate?.risk, 100)
        XCTAssertNotEqual(engine.decide(p)?.san, "e4")
    }

    func testPromotionNoteIsDescriptive() {
        // A quiet promotion must not produce an empty attack note.
        guard let p = Position(fen: "8/4P3/8/8/8/8/k7/6K1 w - - 0 1"), let d = engine.decide(p) else {
            return XCTFail("No decision")
        }
        let attack = d.notes.first { $0.step == .attack }
        XCTAssertNotNil(attack)
        XCTAssertFalse(attack?.text.hasSuffix(": .") ?? true, attack?.text ?? "")
    }

    func testDoesNotWalkASecondPieceIntoAPawnFork() {
        // d5 attacks the knight on c6. Be6 hands the same pawn a second target, and moving
        // the knight allows Qa4+ against the loose e4 knight. Giving up c6 for a pawn
        // (about 2 pawns) while keeping everything else safe is the least bad.
        guard let p = Position(fen: "r1bqkb1r/pp2pppp/2np4/3P4/4n3/2P5/PP3PPP/RNBQKBNR b KQkq - 0 5"),
              let d = engine.decide(p) else { return XCTFail("No decision") }
        XCTAssertNotEqual(d.san, "Be6")
        XCTAssertNotEqual(d.move.from, Sq.parse("c6")!, "\(d.san) runs into Qa4+")
        XCTAssertLessThanOrEqual(engine.analyse(d.move, in: p)?.risk ?? .max, 200, d.san)
        let defense = d.notes.first { $0.step == .defense }?.text ?? ""
        XCTAssertTrue(defense.contains("Moving the knight from c6 fails"), defense)
    }

    func testCountsAPieceMovedEnPriseOnTopOfWhatHangs() {
        guard let p = Position(fen: "r1bqkb1r/pp2pppp/2np4/3P4/4n3/2P5/PP3PPP/RNBQKBNR b KQkq - 0 5") else {
            return XCTFail("Bad FEN")
        }
        let be6 = engine.analyse(Move(from: Sq.parse("c8")!, to: Sq.parse("e6")!), in: p)
        XCTAssertEqual(be6?.risk, 400)
    }

    // Search: positions checked with Stockfish.

    func testFindsSmotheredMateByQueenSacrifice() {
        // Qg8+! Rxg8 Nf7#. One move ahead the queen is simply lost.
        let d = decide("5r1k/6pp/7N/3Q4/8/8/8/6K1 w - - 0 1")
        XCTAssertEqual(d?.san, "Qg8+")
        XCTAssertEqual(d?.source, .checkmate)
        XCTAssertEqual(d?.line, "Qg8+ Rxg8 Nf7#")
        XCTAssertEqual(d?.evaluation, "mate in 2")
    }

    func testFindsQuietMateInTwo() {
        // Kf7! (no check) Kh7 Rh1#. Only the full-width search sees a quiet first move.
        let d = decide("7k/8/5K2/8/8/8/8/6R1 w - - 0 1")
        XCTAssertEqual(d?.san, "Kf7")
        XCTAssertEqual(d?.evaluation, "mate in 2")
    }

    func testFindsQuietRookMateInTwo() {
        // Rh1! Kf8 Rh8#.
        let d = decide("6k1/8/5K2/8/8/8/8/1R6 w - - 0 1")
        XCTAssertEqual(d?.san, "Rh1")
        XCTAssertEqual(d?.evaluation, "mate in 2")
    }

    func testFindsTwoMoveCombination() {
        // Rxd7 Rxd7 Nf6+ and Nxd7, or Nf6+ first: both win a piece (Stockfish +2.2).
        let d = decide("3r2k1/p2b1p1p/1p6/8/4N3/8/5PPP/3R2K1 w - - 0 1")
        XCTAssertTrue(["Rxd7", "Nf6+"].contains(d?.san ?? ""), d?.san ?? "nil")
        XCTAssertFalse(d?.line.isEmpty ?? true)
    }

    func testPrefersMateInOneToLongerMates() {
        // Re8# and Qd8# mate at once; Stockfish also sees longer mates that must not be preferred.
        let d = decide("6k1/5ppp/8/8/8/8/r4PPP/3QR1K1 w - - 0 1")
        XCTAssertTrue(["Re8#", "Qd8#"].contains(d?.san ?? ""), d?.san ?? "nil")
    }

    func testEvaluationFormatting() {
        XCTAssertEqual(formatEvaluation(140), "+1.4")
        XCTAssertEqual(formatEvaluation(-30), "-0.3")
        XCTAssertEqual(formatEvaluation(SearchScore.mate - 3), "mate in 2")
        XCTAssertEqual(formatEvaluation(-(SearchScore.mate - 4)), "mated in 2")
    }

    func testExplainsAllSevenSteps() {
        let d = decide(Position.startFEN)
        XCTAssertEqual(d?.notes.map(\.step), ProcedureStep.allCases)
    }
}
