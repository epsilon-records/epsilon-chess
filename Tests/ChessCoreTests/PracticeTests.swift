import Foundation
import XCTest
@testable import ChessCore

final class PracticeTests: XCTestCase {
    func testNativeCatalogAndFinalBoards() throws {
        let catalog = PracticeLesson.catalog
        XCTAssertEqual(Set(catalog.map(\.id)).count, 10)
        XCTAssertEqual(catalog.filter(\.endgame).count, 4)
        for lesson in catalog {
            var session = try XCTUnwrap(PracticeSession(lesson), lesson.id)
            for i in stride(from: 0, to: lesson.line.count, by: 2) {
                let move = try XCTUnwrap(session.position.legalMoves().first { $0.uci == lesson.line[i] })
                let outcome = session.submit(move)
                if i + 1 == lesson.line.count {
                    XCTAssertEqual(outcome, .complete)
                } else if case .reply(let san) = outcome {
                    XCTAssertFalse(san.isEmpty)
                } else {
                    XCTFail(lesson.id)
                }
                let data = try JSONEncoder().encode(session.progress)
                let saved = try JSONDecoder().decode(PracticeProgress.self, from: data)
                let restored = try XCTUnwrap(PracticeSession(lesson, progress: saved))
                XCTAssertEqual(session.position.fen, restored.position.fen)
                session = restored
            }
            XCTAssertTrue(session.solved)
            XCTAssertEqual(session.progress.accuracy, 100)
            let result = session.position
            func piece(_ name: String) -> Piece? { result.board[Sq.parse(name)!] }
            switch lesson.id {
            case "Fork":
                XCTAssertEqual(piece("h7"), Piece(.knight, .white))
                XCTAssertFalse(result.hasLegalMove)
            case "Pin":
                XCTAssertEqual(piece("b5"), Piece(.bishop, .white))
                XCTAssertFalse(result.legalMoves().contains { $0.from == Sq.parse("c6") })
            case "Skewer": XCTAssertEqual(piece("h7"), Piece(.rook, .white))
            case "Discovery": XCTAssertEqual(piece("b7"), Piece(.knight, .white))
            case "Promotion": XCTAssertEqual(piece("e8"), Piece(.queen, .white))
            case "Opposition":
                XCTAssertEqual(piece("f7"), Piece(.king, .white))
                XCTAssertEqual(piece("d8"), Piece(.king, .black))
            default: XCTAssertTrue(result.isCheckmate, lesson.id)
            }
        }
    }

    func testWrongAndIllegalMovesDoNotAdvance() throws {
        let lesson = try XCTUnwrap(PracticeLesson.catalog.first { $0.id == "Promotion" })
        var session = try XCTUnwrap(PracticeSession(lesson))
        XCTAssertNil(session.progress.accuracy)
        XCTAssertEqual(session.submit(Move(from: 0, to: 1)), .illegal)
        XCTAssertEqual(session.progress.attempts, 0)
        let advance = try XCTUnwrap(session.position.legalMoves().first { $0.uci == "e6e7" })
        XCTAssertEqual(session.submit(advance), .reply("Kg2"))
        let before = session.position.fen
        let rook = try XCTUnwrap(session.position.legalMoves().first { $0.uci == "e7e8r" })
        XCTAssertEqual(session.submit(rook), .retry)
        XCTAssertEqual(session.position.fen, before)
        XCTAssertEqual(session.progress.accuracy, 50)
        let queen = try XCTUnwrap(session.position.legalMoves().first { $0.uci == "e7e8q" })
        XCTAssertEqual(session.submit(queen), .complete)
        XCTAssertEqual(session.submit(queen), .illegal)
        XCTAssertEqual(session.progress.accuracy, 67)
    }

    func testRejectsBrokenReplyAndInvalidSavedStep() throws {
        let lesson = try XCTUnwrap(PracticeLesson.catalog.first)
        let bad = PracticeLesson(
            id: "Broken", endgame: false, fen: lesson.fen,
            line: ["d5f6", "e8e1", "f6h7"], objective: "", hint: "", explanation: "")
        XCTAssertNil(PracticeSession(bad))
        let data = Data(#"{"ply":1,"correct":1,"attempts":1}"#.utf8)
        XCTAssertNil(PracticeSession(lesson, progress: try JSONDecoder().decode(PracticeProgress.self, from: data)))
    }
}
