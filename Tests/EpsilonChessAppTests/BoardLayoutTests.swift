#if os(macOS)
import AppKit
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class BoardLayoutTests: XCTestCase {
    @MainActor
    func testReviewLeavesBothBackRanksUnchanged() async throws {
        let settings = AppSettings.shared
        let previous = settings.boardPerspective
        defer { settings.boardPerspective = previous }
        settings.boardPerspective = .flat
        let model = GameModel(record: try PGNImporter.importGame("1. e4 e5 *").game)

        for cell: CGFloat in [40, 88] {
            for flipped in [false, true] {
                model.flipped = flipped
                XCTAssertEqual(model.whiteAtBottom, !flipped)
                let side = 8 * cell + 4
                @MainActor func render(_ ply: Int?, controls: Bool = true) throws -> CGImage {
                    model.reviewMove(ply)
                    XCTAssertEqual(model.reviewPly, ply)
                    let view = BoardView(model: model, showsAnnotationControls: controls).frame(width: side, height: side + 40)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 1
                    let image = try XCTUnwrap(renderer.cgImage)
                    if controls, let path = ProcessInfo.processInfo.environment["BOARD_RENDER_DIR"] {
                        let dir = URL(fileURLWithPath: path, isDirectory: true)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let name = "\(ply == nil ? "live" : "review")-\(Int(cell))-\(flipped ? "black" : "white").png"
                        try png(image).write(to: dir.appendingPathComponent(name))
                    }
                    return image
                }

                let live = try render(nil)
                let review = try render(1)
                let readOnly = try render(1, controls: false)
                // Only central pawns moved. Exclude the orange review border and shadow.
                func rank(_ image: CGImage, _ row: Int) throws -> Data {
                    let rect = CGRect(x: 2, y: 42 + CGFloat(row) * cell, width: 8 * cell, height: cell)
                    return try png(XCTUnwrap(image.cropping(to: rect.insetBy(dx: 6, dy: 6))))
                }
                for row in [0, 7] {
                    XCTAssertEqual(try rank(readOnly, row), try rank(review, row))
                    XCTAssertEqual(try rank(live, row), try rank(review, row))
                }
                XCTAssertNotEqual(try rank(live, 0), try rank(live, 7))
                XCTAssertNotEqual(try rank(live, flipped ? 4 : 3), try rank(review, flipped ? 4 : 3))
            }
        }
    }

    private func png(_ image: CGImage) throws -> Data {
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }
}
#endif
