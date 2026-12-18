#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class GameImportTests: XCTestCase {
    @MainActor
    func testImportReadsOnceAndRoundTripsThroughPGNFile() async throws {
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        var reads = 0
        try model.importPGN(read: {
            reads += 1
            return "1. e4{note}e5 (1... c5) 2. Nf3 *"
        }, confirm: { XCTFail("No game in progress"); return false })
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(model.record.sanMoves, ["e4", "e5", "Nf3"])
        XCTAssertEqual(model.humanColor, .black)
        let fen = model.position.fen
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pgn")
        defer { try? FileManager.default.removeItem(at: file) }
        try model.annotatedPGN.write(to: file, atomically: true, encoding: .utf8)
        let other = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        try other.importPGN(read: { try String(contentsOf: file, encoding: .utf8) }, confirm: { true })
        XCTAssertEqual(other.position.fen, fen)
        XCTAssertEqual(other.record.sanMoves, model.record.sanMoves)
        other.loadPosition(try XCTUnwrap(Position(fen: fen)))
        XCTAssertEqual(other.position.fen, fen)
        XCTAssertEqual(try PGNImporter.importGame(other.annotatedPGN).game.start.fen, fen)
    }

    @MainActor
    func testErrorsAndCancellationPreserveCurrentGame() async throws {
        let active = try PGNImporter.importGame("1. d4 d5 *").game
        let model = GameModel(competitive: false, record: active, human: .white) { _ in }
        model.reviewMove(1)
        let before = model.position.fen
        let invalid: [String?] = [nil, "", " \r\n", "{only}", "1.", "1. e4 e4", "[FEN \"bad\"]\n*",
                                  "1. e4 {unfinished", "1. e4 (1. d4", "1. e4 * garbage"]
        for source in invalid {
            XCTAssertThrowsError(try model.importPGN(read: { source }, confirm: {
                XCTFail("Validate before asking to replace"); return true
            }))
            XCTAssertEqual(model.position.fen, before)
            XCTAssertEqual(model.record.sanMoves, active.sanMoves)
        }
        var prompts = 0
        try model.importPGN(read: { "1. c4 *" }, confirm: { prompts += 1; return false })
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(model.position.fen, before)
        XCTAssertEqual(model.record.sanMoves, active.sanMoves)
        try model.importPGN(read: { "1. c4 *" }, confirm: { prompts += 1; return true })
        XCTAssertEqual(prompts, 2)
        XCTAssertFalse(model.isReviewing)
        XCTAssertEqual(model.record.sanMoves, ["c4"])
    }

    @MainActor
    func testCompetitiveAndPromotionBlockEvenReadingClipboard() async throws {
        let settings = AppSettings.shared
        let saved = settings.autoQueen
        defer { settings.autoQueen = saved }
        settings.autoQueen = false
        let start = try XCTUnwrap(Position(fen: "4k3/P7/8/8/8/8/8/4K3 w - - 0 1"))
        let promoting = GameModel(competitive: false, record: GameRecord(start: start), human: .white) { _ in }
        promoting.tap(try XCTUnwrap(Sq.parse("a7")))
        promoting.tap(try XCTUnwrap(Sq.parse("a8")))
        XCTAssertNotNil(promoting.promotionChoices)
        for model in [promoting, GameModel(competitive: true, record: GameRecord())] {
            let before = model.position.fen
            XCTAssertFalse(model.canImportGame)
            try model.importPGN(read: { XCTFail("Unexpected clipboard read"); return "1. e4 *" },
                                confirm: { XCTFail("Unexpected confirmation"); return true })
            XCTAssertEqual(model.position.fen, before)
        }
        XCTAssertNotNil(promoting.promotionChoices)
    }
}
#endif
