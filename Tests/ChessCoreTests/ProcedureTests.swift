@testable import ChessCore
import XCTest

final class ProcedureTests: XCTestCase {
    private let engine = ProcedureEngine()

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

    func testExplainsAllSevenSteps() {
        let d = decide(Position.startFEN)
        XCTAssertEqual(d?.notes.map(\.step), ProcedureStep.allCases)
    }
}
