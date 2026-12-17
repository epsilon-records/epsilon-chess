import XCTest
@testable import ChessCore
final class OpeningCandidateTests: XCTestCase {
    func testOpeningValidation() {
        let candidate = OpeningCandidate(moves: ["e2e4", "c7c5", "g1f3"])
        XCTAssertEqual(candidate?.san, ["e4", "c5", "Nf3"])
        XCTAssertNil(OpeningCandidate(moves: ["e2e4", "e2e5"]))
        XCTAssertNil(OpeningCandidate(moves: []))
    }
}
