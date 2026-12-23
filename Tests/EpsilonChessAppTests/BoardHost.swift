#if os(macOS)
import AppKit
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

/// A real window around a board, so tests cover SwiftUI's focus and event routing.
/// scripts/check-review-accessibility.swift covers the accessibility tree, which
/// a test process does not serve.
@MainActor
final class BoardHost {
    let window: NSWindow
    private let view: NSView

    init(_ content: some View, size: CGSize) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
        window.contentView = view
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(250))
        view.layoutSubtreeIfNeeded()
    }

    func close() { window.close() }

    /// Points are measured from the top left of the content.
    func click(_ point: CGPoint) {
        let location = CGPoint(x: point.x, y: view.bounds.height - point.y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard
                let event = NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { continue }
            window.sendEvent(event)
        }
    }

    /// Arrow keys carry the same numeric-pad and function flags as a real keyboard.
    func press(_ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
            else { continue }
            window.sendEvent(event)
        }
    }

    func arrow(_ key: Int, keyCode: UInt16) {
        press(String(UnicodeScalar(key)!), keyCode: keyCode, flags: [.numericPad, .function])
    }

    func image() throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// Names of squares that differ between two images of a hosted board.
    static func changedSquares(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, whiteAtBottom: Bool) -> Set<String> {
        let scale = CGFloat(a.pixelsWide) / a.size.width
        // BoardView pads the grid by two points.
        let cell = (a.size.width - 4) / 8
        func differs(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let px = Int((2 + x) * scale), py = Int((2 + BoardView.toolbarHeight + y) * scale)
            return a.colorAt(x: px, y: py) != b.colorAt(x: px, y: py)
        }
        return Set(
            (0..<64).filter { square in
                let row = CGFloat(whiteAtBottom ? 7 - Sq.rank(square) : Sq.rank(square)) * cell
                let column = CGFloat(whiteAtBottom ? Sq.file(square) : 7 - Sq.file(square)) * cell
                // The cursor ring covers half a point to 3.5 points inside each edge.
                return stride(from: CGFloat(6), to: cell - 6, by: 1).contains { step in
                    differs(column + step, row + 2) || differs(column + step, row + cell - 2)
                        || differs(column + 2, row + step) || differs(column + cell - 2, row + step)
                }
            }.map(Sq.name))
    }
}
#endif
