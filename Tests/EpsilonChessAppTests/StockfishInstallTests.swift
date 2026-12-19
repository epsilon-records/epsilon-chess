#if os(macOS)
import XCTest
@testable import EpsilonChessApp

final class StockfishInstallTests: XCTestCase {
    func testInvalidArchiveCannotPublishOrReplaceAnEngine() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: Stockfish.binary.lastPathComponent)
        try Data("invalid".utf8).write(to: file)
        XCTAssertThrowsError(try Stockfish.install(file, into: root)) {
            XCTAssertTrue($0.localizedDescription.contains("checksum"))
        }
        XCTAssertThrowsError(try Stockfish.verify(file, hash: Stockfish.binaryHash))
        XCTAssertEqual(try Data(contentsOf: file), Data("invalid".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)
    }
}
#endif
