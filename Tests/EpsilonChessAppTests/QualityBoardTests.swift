#if os(macOS)
import AppKit
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class QualityBoardTests: XCTestCase {
    @MainActor
    private func assertKingDisplay(_ position: Position, at square: Int, mate: Bool) {
        let marks = BoardView.Marks(position: position, targets: [])
        XCTAssertTrue(position.isInCheck)
        XCTAssertEqual(position.isCheckmate, mate)
        XCTAssertEqual(marks.checkedKing, mate ? nil : square)
        XCTAssertEqual(marks.checkmateKing, mate ? square : nil)
        XCTAssertEqual(marks.checkAccessibilityValue(at: square), mate ? "Checkmate" : "King in check")
    }

    @MainActor
    func testPositionExplanationPreservesAdjudicationInReview() async throws {
        enum Ending: CaseIterable { case resignation, timeout, agreement }
        for ending in Ending.allCases {
            var game = try PGNImporter.importGame("1. e4 d5 2. Bb5+ *").game
            let e8 = try XCTUnwrap(Sq.parse("e8"))
            XCTAssertTrue(game.current.hasLegalMove)
            assertKingDisplay(game.current, at: e8, mate: false)
            switch ending {
            case .resignation: game.resign(.black)
            case .timeout: game.flagFell(.black)
            case .agreement: game.agreeDraw()
            }
            let result = try XCTUnwrap(game.result)
            let model = GameModel(competitive: true, record: game)
            XCTAssertFalse(model.position.hasLegalMove)
            assertKingDisplay(model.position, at: e8, mate: false)
            model.reviewMove(1)
            let earlier = try XCTUnwrap(model.displayedPositionExplanation)
            XCTAssertFalse(model.position.isInCheck)
            model.reviewMove(3)
            XCTAssertEqual(model.reviewPly, 3)
            XCTAssertTrue(model.status.contains(result.description))
            XCTAssertFalse(model.position.hasLegalMove)
            assertKingDisplay(model.position, at: e8, mate: false)
            XCTAssertNil(model.displayedPositionExplanation)
            model.reviewMove(1)
            XCTAssertEqual(model.displayedPositionExplanation, earlier)
            model.reviewMove(nil)
            XCTAssertNil(model.displayedPositionExplanation)
            assertKingDisplay(model.position, at: e8, mate: false)
        }
    }

    @MainActor
    func testPositionExplanationRespectsLiveCompetitiveRestrictions() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 *").game
        let local = GameModel(competitive: false, record: game)
        XCTAssertNotNil(local.displayedPositionExplanation)
        let live = GameModel(competitive: true, record: game)
        XCTAssertNil(live.displayedPositionExplanation)
        live.reviewMove(1)
        XCTAssertNil(live.displayedPositionExplanation)
    }

    @MainActor
    func testCompetitiveReviewIncludesFinalPly() async throws {
        let game = try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game
        let model = GameModel(competitive: true, record: game)
        XCTAssertNotNil(model.result)
        let e1 = try XCTUnwrap(Sq.parse("e1"))
        assertKingDisplay(model.position, at: e1, mate: true)
        model.reviewMove(3)
        XCTAssertFalse(model.position.isCheckmate)
        XCTAssertNotNil(model.displayedPositionExplanation)
        model.reviewMove(4)
        assertKingDisplay(model.position, at: e1, mate: true)
        XCTAssertEqual(model.reviewPly, 4)
        XCTAssertEqual(model.lastMove?.uci, "d8h4")
        model.reviewMove(nil)
        XCTAssertFalse(model.isReviewing)
        XCTAssertTrue(model.qualities.isEmpty)

        let active = try PGNImporter.importGame("1. e4 e5 *").game
        let live = GameModel(competitive: true, record: active)
        live.reviewMove(1)
        XCTAssertNil(live.result)
        XCTAssertTrue(live.qualities.isEmpty)
    }

    @MainActor
    func testFlatBoardBadgeRendersOnDestination() async throws {
        let settings = AppSettings.shared
        let oldPreference = settings.liveQuality
        let oldPerspective = settings.boardPerspective
        defer {
            settings.liveQuality = oldPreference
            settings.boardPerspective = oldPerspective
        }
        settings.liveQuality = true
        settings.boardPerspective = .flat
        let game = try PGNImporter.importGame("1. e4 e5 *").game
        let model = GameModel(competitive: false, record: game)
        model.reviewMove(1)
        let deadline = ContinuousClock.now + .seconds(5)
        while model.displayedQuality == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.displayedQuality?.label, "Book")
        model.reviewMove(0)
        XCTAssertNil(model.displayedQuality)
        model.reviewMove(1)
        XCTAssertEqual(model.displayedQuality?.label, "Book")

        for cell: CGFloat in [40, 88] {
            for flipped in [false, true] {
                model.flipped = flipped
                let side = 8 * cell + 4  // BoardView adds two points on each edge.
                let grid = try XCTUnwrap(BoardCoordinates.displayPosition(for: 28, whiteAtBottom: !flipped))
                let x = 2 + CGFloat(grid.column) * cell
                let y = 40 + 2 + CGFloat(grid.row) * cell
                let corner = CGRect(x: x + cell / 2, y: y, width: cell / 2, height: cell / 2)
                let other = CGRect(x: x, y: y + cell * 0.75, width: cell / 4, height: cell / 4)
                @MainActor func render(_ enabled: Bool) throws -> CGImage {
                    settings.liveQuality = enabled
                    let renderer = ImageRenderer(content: BoardView(model: model).frame(width: side, height: side + 40))
                    renderer.scale = 1
                    return try XCTUnwrap(renderer.cgImage)
                }
                let without = try render(false)
                let withBadge = try render(true)
                XCTAssertNotEqual(try png(without, corner), try png(withBadge, corner))
                XCTAssertEqual(try png(without, other), try png(withBadge, other))
                if let path = ProcessInfo.processInfo.environment["QUALITY_RENDER_DIR"] {
                    let dir = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let url = dir.appendingPathComponent("e4-\(Int(cell))-\(flipped ? "black" : "white").png")
                    try png(withBadge, nil).write(to: url)
                }
            }
        }
    }

    private func png(_ image: CGImage, _ rect: CGRect?) throws -> Data {
        let crop = try XCTUnwrap(
            image.cropping(to: rect ?? CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
    }
}
#endif
