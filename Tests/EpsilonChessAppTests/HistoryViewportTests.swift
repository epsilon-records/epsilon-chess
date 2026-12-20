#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class HistoryViewportTests: XCTestCase {
    @MainActor
    func testOneScrollerUsesRemainingHeightOrIncludesOversizeHeading() async throws {
        _ = NSApplication.shared
        for size in [CGSize(width: 240, height: 550), CGSize(width: 272, height: 670)] {
            for heading in [CGFloat(184), 238, 800] {
                let content = HistoryViewport {
                    Color.clear.frame(height: heading)
                } moves: { viewport in
                    Color.clear.frame(height: viewport.height + 900)
                }
                let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                                      styleMask: .borderless, backing: .buffered, defer: true)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                let scrolls = scrollViews(in: host)
                XCTAssertEqual(scrolls.count, 1)
                let scroll = try XCTUnwrap(scrolls.first)
                let pinned = heading < size.height
                XCTAssertEqual(scroll.frame.height, pinned ? size.height - heading : size.height, accuracy: 1)
                let document = try XCTUnwrap(scroll.documentView)
                XCTAssertEqual(document.frame.height, scroll.frame.height + 900 + (pinned ? 0 : heading), accuracy: 1)
            }
        }
    }

    @MainActor private func scrollViews(in view: NSView) -> [NSScrollView] {
        let own = (view as? NSScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }
}
#endif
