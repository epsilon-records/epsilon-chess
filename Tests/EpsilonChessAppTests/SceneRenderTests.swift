#if os(macOS)
import AppKit
import ChessCore
import SceneKit
import XCTest
@testable import EpsilonChessApp

/// Offscreen pixels of the real 3D board, because scene nodes can exist without drawing.
final class SceneRenderTests: XCTestCase {
    @MainActor
    func testPremoveOverlaysFollowOrientationAndClearWithoutRemovingArrows() async throws {
        let coordinator = SceneKitBoardRepresentable.Coordinator()
        let root = coordinator.scene.rootNode
        let from = try XCTUnwrap(Sq.parse("e7"))
        let to = try XCTUnwrap(Sq.parse("e5"))
        let move = Move(from: from, to: to)
        XCTAssertEqual(move.premoveDescription(at: from), ", Premove queued to e5")
        XCTAssertEqual(move.premoveDescription(at: to), ", Premove destination from e7")
        XCTAssertEqual(move.premoveDescription(at: 0), "")
        var state = BoardOverlayState(
            badgeSquare: nil, badge: nil, selectedSquare: nil, keyboardSquare: nil, legalTargets: [],
            showLegalMoves: false, lastMoveSquares: [], checkedKing: nil, checkmateKing: nil, hintSquares: [],
            arrows: [(0, 8)], annotationSquares: [], annotationTarget: nil, motion: nil, reduceMotion: true)
        for white in [true, false] {
            state.premoves = [move]
            SceneKitBoardRepresentable.updateOverlays(root: root, coordinator: coordinator,
                                                      overlays: state, whiteAtBottom: white)
            let start = try XCTUnwrap(root.childNode(withName: "overlay_premove_from_\(from)", recursively: false))
            XCTAssertEqual(start.position.z, white ? -2.5 : 2.5)
            XCTAssertNotNil(root.childNode(withName: "overlay_premove_to_\(to)", recursively: false))
            XCTAssertNotNil(root.childNode(withName: "overlay_premove_shaft", recursively: false))
            state.premoves = []
            SceneKitBoardRepresentable.updateOverlays(root: root, coordinator: coordinator,
                                                      overlays: state, whiteAtBottom: white)
            XCTAssertFalse(root.childNodes.contains { $0.name?.hasPrefix("overlay_premove") == true })
            XCTAssertNil(root.childNode(withName: "overlay_arrow_head_1", recursively: false))
            XCTAssertNotNil(root.childNode(withName: "overlay_arrow_head_0", recursively: false))
        }
    }

    @MainActor
    func testArrowHeadAndShaftRender() async throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "Offscreen SceneKit needs Metal")
        let coordinator = SceneKitBoardRepresentable.Coordinator()
        let root = coordinator.scene.rootNode
        let overlays = BoardOverlayState(
            badgeSquare: nil, badge: nil, selectedSquare: nil, keyboardSquare: nil, legalTargets: [],
            showLegalMoves: false, lastMoveSquares: [], checkedKing: nil, checkmateKing: nil, hintSquares: [],
            arrows: [(Sq.parse("d2")!, Sq.parse("d4")!)], annotationSquares: [],
            annotationTarget: nil, motion: nil, reduceMotion: true)
        SceneKitBoardRepresentable.updateCamera(root: root, perspective: .cinematic)
        SceneKitBoardRepresentable.updateOverlays(root: root, coordinator: coordinator,
                                                  overlays: overlays, whiteAtBottom: true)
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = coordinator.scene
        renderer.pointOfView = try XCTUnwrap(root.childNode(withName: "board_camera", recursively: false))
        renderer.autoenablesDefaultLighting = true
        func snapshot() throws -> NSBitmapImageRep {
            let image = renderer.snapshot(atTime: 0, with: CGSize(width: 512, height: 512), antialiasingMode: .none)
            return NSBitmapImageRep(cgImage: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        }
        let drawn = try snapshot()
        for part in ["line", "head"] {
            let node = try XCTUnwrap(root.childNode(withName: "overlay_arrow_\(part)_0", recursively: false))
            node.isHidden = true
            let withoutPart = try snapshot()
            node.isHidden = false
            var changed = 0
            for y in 0..<drawn.pixelsHigh {
                for x in 0..<drawn.pixelsWide where drawn.colorAt(x: x, y: y) != withoutPart.colorAt(x: x, y: y) {
                    changed += 1
                }
            }
            XCTAssertGreaterThan(changed, 10, part)
        }
    }
}
#endif
