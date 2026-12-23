#if os(macOS)
import AppKit
import ChessCore
import SceneKit
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class HighlightContrastTests: XCTestCase {
    // Compare the rendered mark with the same pixels on the original tile.
    // Require at least one tile width of high-contrast pixels, not one lucky sample.
    private func check(
        _ plain: NSBitmapImageRep, _ marked: NSBitmapImageRep,
        width: Int, label: String
    ) throws {
        func luminance(_ color: NSColor) -> Double {
            func linear(_ value: CGFloat) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                + 0.0722 * linear(color.blueComponent)
        }
        // The 3D samples are d5 and e5, both close to the center of the image.
        let mid = plain.pixelsWide / 2
        let radius = min(mid, width * 2)
        var ratios: [Double] = []
        for y in (mid - radius)..<(mid + radius) {
            for x in (mid - radius)..<(mid + radius) {
                let a = try XCTUnwrap(plain.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let b = try XCTUnwrap(marked.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let first = luminance(a), second = luminance(b)
                let ratio = (max(first, second) + 0.05) / (min(first, second) + 0.05)
                if ratio >= 3 { ratios.append(ratio) }
            }
        }
        print(
            "MEASURE \(label) pixels >= 3:1 = \(ratios.count), required \(width), median \(ratios.isEmpty ? 0 : ratios.sorted()[ratios.count / 2])"
        )
        XCTAssertGreaterThanOrEqual(ratios.count, width, label)
    }

    @MainActor
    func testFlatHighlightContrast() async throws {
        for side in [370, 708] {
            let cell = CGFloat(side - 4) / 8
            for (name, tile) in [("d5", BoardTheme.green.light), ("e5", BoardTheme.green.dark)] {
                @MainActor func render(_ marked: Bool) throws -> NSBitmapImageRep {
                    let content = tile.overlay {
                        if marked { AnnotationHighlight(cell: cell) }
                    }.frame(width: cell, height: cell)
                    return NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: content).cgImage))
                }
                try check(render(false), render(true), width: Int(cell), label: "flat \(side) \(name)")
            }
        }
    }

    @MainActor
    func testSceneHighlightContrast() async throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "Offscreen SceneKit needs Metal")
        let coordinator = SceneKitBoardRepresentable.Coordinator()
        let root = coordinator.scene.rootNode
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = coordinator.scene
        renderer.pointOfView = try XCTUnwrap(root.childNode(withName: "board_camera", recursively: false))
        renderer.autoenablesDefaultLighting = true
        for side in [370, 708] {
            let size = CGSize(width: side, height: side)
            for perspective in BoardPerspective.allCases where perspective != .flat {
                SceneKitBoardRepresentable.updateCamera(root: root, perspective: perspective)
                @MainActor func render(_ squares: Set<Int>) throws -> NSBitmapImageRep {
                    let overlays = BoardOverlayState(
                        badgeSquare: nil, badge: nil, selectedSquare: nil, keyboardSquare: nil, legalTargets: [],
                        showLegalMoves: false, lastMoveSquares: [], checkedKing: nil, checkmateKing: nil,
                        hintSquares: [], arrows: [], annotationSquares: squares, annotationTarget: nil,
                        motion: nil, reduceMotion: true)
                    SceneKitBoardRepresentable.updateOverlays(
                        root: root, coordinator: coordinator,
                        overlays: overlays, whiteAtBottom: true)
                    let image = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .none)
                    return NSBitmapImageRep(
                        cgImage: try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil)))
                }
                let plain = try render([])
                for name in ["d5", "e5"] {
                    try check(
                        plain, render([Sq.parse(name)!]), width: side / 8, label: "\(perspective) \(side) \(name)")
                }
            }
        }
    }
}
#endif
