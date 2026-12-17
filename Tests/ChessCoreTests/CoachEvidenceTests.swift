import XCTest
@testable import ChessCore
final class CoachEvidenceTests: XCTestCase {
    func testValidation() {
        let e = CoachEvidence(position: .start, continuation: ["e2e4", "e7e5"])
        XCTAssertEqual(e?.san, ["e4", "e5"])
        XCTAssertNil(CoachEvidence(position: .start, continuation: ["e2e4", "e2e5"]))
        XCTAssertNil(CoachEvidence(position: .start, continuation: []))
    }
}
