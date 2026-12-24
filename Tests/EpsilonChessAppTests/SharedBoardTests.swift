#if os(macOS)
import AppKit
import ChessCore
import SwiftUI
import XCTest

final class SharedBoardTests: XCTestCase {
    @MainActor
    func testSharedBoardCapture() async throws {
        for flipped in [false, true] {
            for scale: CGFloat in [1, 2] {
                let size = Int(256 * scale)
                let frame = try XCTUnwrap(
                    SharedBoard.image(
                        fen: "4k3/8/8/8/8/8/4R3/r3K3 b - - 0 1", size: size,
                        flipped: flipped, coordinates: true, light: 0xede6d1, dark: 0x769656,
                        selected: 4, legal: [0, 20], last: [52, 36], check: 60))
                let view = Image(decorative: frame, scale: scale).resizable()
                    .interpolation(.none).frame(width: 256, height: 256)
                let renderer = ImageRenderer(content: view)
                renderer.scale = scale
                let capture = try XCTUnwrap(renderer.cgImage)
                XCTAssertEqual(capture.width, size)
                XCTAssertEqual(capture.height, size)
                let attachment = XCTAttachment(image: NSImage(cgImage: capture, size: NSSize(width: 256, height: 256)))
                attachment.name = "Shared board flipped=\(flipped) scale=\(scale)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
}
#endif
