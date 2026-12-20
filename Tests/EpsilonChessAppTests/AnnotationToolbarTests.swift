#if os(macOS)
import AppKit
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class AnnotationToolbarTests: XCTestCase {
    @MainActor
    func testAnnotationToolbarFitsAndLeavesTheGridInPlace() async throws {
        let settings = AppSettings.shared
        let previous = settings.boardPerspective
        let saved = UserDefaults.standard.data(forKey: "boardAnnotations.v1")
        defer {
            settings.boardPerspective = previous
            UserDefaults.standard.set(saved, forKey: "boardAnnotations.v1")
        }
        settings.boardPerspective = .flat
        UserDefaults.standard.removeObject(forKey: "boardAnnotations.v1")
        let model = GameModel(competitive: true, record: try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game)
        // The smallest game window leaves a 370-point board. 88-point squares match a wide one.
        for side: CGFloat in [370, 708] {
            for ply: Int? in [nil, 1, 4] {
                model.reviewMove(ply)
                let name = "\(Int(side))-\(ply.map(String.init) ?? "live")"
                @MainActor func render(_ state: String) async throws -> NSBitmapImageRep {
                    let host = BoardHost(BoardView(model: model), size: CGSize(width: side, height: side + BoardView.toolbarHeight))
                    defer { host.close() }
                    try await host.settle()
                    let image = try host.image()
                    if let path = ProcessInfo.processInfo.environment["BOARD_RENDER_DIR"] {
                        let dir = URL(fileURLWithPath: path, isDirectory: true)
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        try image.representation(using: .png, properties: [:])?
                            .write(to: dir.appendingPathComponent("annotations-\(name)-\(state).png"))
                    }
                    return image
                }
                let plain = try await render("none")
                let square = Sq.parse("d5")!
                model.toggleAnnotationSquare(square)
                let marked = try await render("marked")
                XCTAssertEqual(BoardHost.changedSquares(plain, marked, whiteAtBottom: model.whiteAtBottom), ["d5"], name)
                AnnotationCommand.clearMarks.perform(on: model)
                let cleared = try await render("cleared")
                XCTAssertEqual(BoardHost.changedSquares(plain, cleared, whiteAtBottom: model.whiteAtBottom), [], name)
                let toolbar = NSHostingView(rootView: AnnotationToolbar(model: model, perform: { _ in }, editNote: {}))
                XCTAssertLessThanOrEqual(toolbar.fittingSize.width, 240)
                XCTAssertGreaterThanOrEqual(toolbar.fittingSize.height, 28)
                XCTAssertLessThanOrEqual(toolbar.fittingSize.height, BoardView.toolbarHeight)
            }
        }
    }

    func testSquareLabelsDescribeMarks() {
        let arrows = [(from: 12, to: 28), (from: 12, to: 20), (from: 1, to: 18)]
        XCTAssertEqual(BoardAnnotationLabel.suffix(for: 12, squares: [12], arrows: arrows), ", highlighted, arrow to e3 and e4")
        XCTAssertEqual(BoardAnnotationLabel.suffix(for: 28, squares: [12], arrows: arrows), "")
    }
}
#endif
