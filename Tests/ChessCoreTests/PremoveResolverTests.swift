import XCTest
@testable import ChessCore

final class PremoveResolverTests: XCTestCase {
    private func move(_ from: String, _ to: String, promotion: PieceKind? = nil) -> Move {
        Move(from: Sq.parse(from)!, to: Sq.parse(to)!, promotion: promotion)
    }

    func testWhitePremoveAfterOpponentReply() {
        var game = GameRecord()
        for uci in ["e2e4", "e7e5"] {
            XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == uci }!))
        }
        XCTAssertEqual(PremoveResolver.resolve(move("g1", "f3"), in: game.current, for: .white)?.uci, "g1f3")
        XCTAssertNil(PremoveResolver.resolve(move("g8", "f6"), in: game.current, for: .black))
    }

    func testBlackPremove() {
        var game = GameRecord()
        XCTAssertTrue(game.play(game.current.legalMoves().first { $0.uci == "e2e4" }!))
        XCTAssertEqual(PremoveResolver.resolve(move("e7", "e5"), in: game.current, for: .black)?.uci, "e7e5")
    }

    func testIllegalMoveAndMissingSource() {
        XCTAssertNil(PremoveResolver.resolve(move("e2", "e5"), in: .start, for: .white))
        XCTAssertNil(PremoveResolver.resolve(move("e3", "e4"), in: .start, for: .white))
    }

    func testCheckInvalidatesPremove() throws {
        let p = try XCTUnwrap(Position(fen: "4r1k1/8/8/8/8/8/P7/4K3 w - - 0 1"))
        XCTAssertNil(PremoveResolver.resolve(move("a2", "a3"), in: p, for: .white))
    }

    func testCastlingAndPromotion() throws {
        let p = try XCTUnwrap(Position(fen: "4k3/1P6/8/8/8/8/8/R3K2R w KQ - 0 1"))
        XCTAssertEqual(PremoveResolver.resolve(move("e1", "g1"), in: p, for: .white)?.isCastle, true)
        XCTAssertEqual(PremoveResolver.resolve(move("b7", "b8"), in: p, for: .white)?.promotion, .queen)
        XCTAssertEqual(
            PremoveResolver.resolve(move("b7", "b8", promotion: .knight), in: p, for: .white)?.promotion, .knight)
    }
}
