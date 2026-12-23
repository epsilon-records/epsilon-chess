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
                let window = NSWindow(
                    contentRect: CGRect(origin: .zero, size: size),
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

    @MainActor
    func testLegendCollapseRevealsSelectionWithoutViewportOrPlyChange() async throws {
        _ = NSApplication.shared
        let size = CGSize(width: 256, height: 200)
        let history = HistoryRows(count: 80, blackStarts: false)
        let legend = LegendState()
        var requests = 0
        let view = LegendFixture(legend: legend, size: size, columns: history.columns(in: size)) {
            requests += 1
        }
        let host = BoardHost(view, size: size)
        defer { host.close() }
        try await host.settle()
        XCTAssertEqual(requests, 1)
        legend.expanded = true
        try await host.settle()
        XCTAssertEqual(requests, 1, "Opening the legend should leave manual scrolling alone")
        legend.expanded = false
        try await host.settle()
        XCTAssertEqual(requests, 2, "Collapsing the legend must reveal the same selected turn")
    }

    private final class LegendState: ObservableObject {
        @Published var expanded = false
    }

    private struct LegendFixture: View {
        @ObservedObject var legend: LegendState
        let size: CGSize
        let columns: [Range<Int>]
        let reveal: () -> Void

        var body: some View {
            Color.clear.modifier(
                HistoryScrollSelection(
                    ply: 79, size: size, columns: columns,
                    legendExpanded: legend.expanded, reveal: reveal))
        }
    }

    @MainActor private func scrollViews(in view: NSView) -> [NSScrollView] {
        let own = (view as? NSScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }
}
#endif
