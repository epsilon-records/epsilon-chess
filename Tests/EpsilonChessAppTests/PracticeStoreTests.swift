#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class PracticeStoreTests: XCTestCase {
    func testReopenRetryResumeAndRestartAreLessonLocal() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PracticeStore(defaults: defaults)
        let fork = try XCTUnwrap(PracticeLesson.catalog.first { $0.id == "Fork" })
        let pin = try XCTUnwrap(PracticeLesson.catalog.first { $0.id == "Pin" })
        var first = try XCTUnwrap(store.load(fork))
        let moves = first.position.legalMoves()
        XCTAssertEqual(first.submit(try XCTUnwrap(moves.first { $0.uci == "d5b4" })), .retry)
        XCTAssertEqual(first.submit(try XCTUnwrap(moves.first { $0.uci == "d5f6" })), .reply("Kf7"))
        store.save(first)

        var second = try XCTUnwrap(store.load(pin))
        let bishop = try XCTUnwrap(second.position.legalMoves().first { $0.uci == "f1b5" })
        XCTAssertEqual(second.submit(bishop), .complete)
        store.save(second)

        let reopened = PracticeStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        let resumed = try XCTUnwrap(reopened.load(fork))
        XCTAssertEqual(resumed.progress.accuracy, 50)
        XCTAssertEqual(resumed.position.fen, first.position.fen)
        XCTAssertTrue(try XCTUnwrap(reopened.load(pin)).solved)
        XCTAssertEqual(reopened.load(pin, restart: true)?.progress, PracticeProgress())
        XCTAssertEqual(store.load(pin)?.progress, PracticeProgress())
        XCTAssertEqual(store.load(fork)?.progress, first.progress)
    }

    func testCorruptOrInflatedProgressFallsBackToFreshLesson() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PracticeStore(defaults: defaults)
        let fork = try XCTUnwrap(PracticeLesson.catalog.first { $0.id == "Fork" })
        for raw in ["broken", #"{"ply":2,"attempts":2,"correct":2}"#] {
            defaults.set(Data(raw.utf8), forKey: "practice.v1.Fork")
            XCTAssertEqual(store.load(fork)?.progress, PracticeProgress())
        }
    }
}
#endif
