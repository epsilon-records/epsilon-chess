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
        let model = GameModel(competitive: true, record: try PGNImporter.importGame("1. e4 e5 *").game)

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
                    if let path = ProcessInfo.processInfo.environment["BOARD_RENDER_DIR"] {
                        let dir = URL(fileURLWithPath: path, isDirectory: true)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let state = controls ? (ply == nil ? "live" : "review") : "read-only"
                        let name = "\(state)-\(Int(cell))-\(flipped ? "black" : "white").png"
                        try png(image).write(to: dir.appendingPathComponent(name))
                    }
                    return image
                }

                let live = try render(nil)
                let review = try render(1)
                let readOnly = try render(1, controls: false)
                // The four-point review stroke casts a shadow up to 11 pixels inward
                // at scale 1. Clip only the board perimeter when comparing states.
                func rank(_ image: CGImage, _ row: Int, margin: CGFloat = 12) throws -> Data {
                    let board = CGRect(x: 2, y: 42, width: 8 * cell, height: 8 * cell)
                    let strip = CGRect(x: board.minX, y: board.minY + CGFloat(row) * cell,
                                       width: board.width, height: cell)
                    // The adjacent last-move highlight also casts a shadow across ranks.
                    let interior = strip.insetBy(dx: 0, dy: margin == 0 ? 0 : 6)
                    let rect = interior.intersection(board.insetBy(dx: margin, dy: margin))
                    return try png(XCTUnwrap(image.cropping(to: rect)))
                }
                for row in [0, 7] {
                    let sample = "cell=\(cell) flipped=\(flipped) row=\(row)"
                    // Identical review styling lets us check even the outermost pixels.
                    XCTAssertEqual(try rank(readOnly, row, margin: 0), try rank(review, row, margin: 0), sample)
                    XCTAssertEqual(try rank(live, row), try rank(review, row), sample)
                }
                XCTAssertNotEqual(try rank(live, 0), try rank(live, 7))
                XCTAssertNotEqual(try rank(live, flipped ? 4 : 3), try rank(review, flipped ? 4 : 3))
            }
        }
    }

    @MainActor
    func testCheckmateKeepsUnchangedRookInPlace() async throws {
        let settings = AppSettings.shared
        let previous = settings.boardPerspective
        defer { settings.boardPerspective = previous }
        settings.boardPerspective = .flat
        let record = try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game
        let model = GameModel(competitive: true, record: record)
        model.flipped = false
        @MainActor func rook(at ply: Int) throws -> Data {
            model.reviewMove(ply)
            XCTAssertEqual(model.position.isCheckmate, ply == 4)
            let board = BoardView(model: model).frame(width: 452, height: 452 + BoardView.toolbarHeight)
            let renderer = ImageRenderer(content: board)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            // Compare the same a1 interior before and after the mating move.
            let rect = CGRect(x: 14, y: BoardView.toolbarHeight + 7 * 56 + 14, width: 32, height: 32)
            return try png(XCTUnwrap(image.cropping(to: rect)))
        }
        XCTAssertEqual(try rook(at: 3), try rook(at: 4))
    }

    private func png(_ image: CGImage) throws -> Data {
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }
}
#endif
