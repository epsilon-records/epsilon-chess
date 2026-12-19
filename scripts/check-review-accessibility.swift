// Drives a running Epsilon Chess through the macOS accessibility API, the same
// interface VoiceOver reads. It does not test speech or VoiceOver's own cursor.
// Usage: swift scripts/check-review-accessibility.swift PID. Needs Accessibility permission.
import AppKit
import ApplicationServices

guard CommandLine.arguments.count == 2, let pid = pid_t(CommandLine.arguments[1]) else {
    fatalError("Usage: check-review-accessibility.swift PID")
}
let app = AXUIElementCreateApplication(pid)

func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
}
func text(_ element: AXUIElement) -> String {
    for name in [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute] {
        if let string = value(element, name) as? String, !string.isEmpty { return string }
    }
    return ""
}
func role(_ element: AXUIElement) -> String { value(element, kAXRoleAttribute) as? String ?? "" }
func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func all(_ element: AXUIElement, _ match: (AXUIElement) -> Bool) -> [AXUIElement] {
    match(element) ? [element] : children(element).flatMap { all($0, match) }
}
func dump(_ element: AXUIElement, _ depth: Int = 0) {
    print(String(repeating: " ", count: depth) + role(element), text(element))
    children(element).forEach { dump($0, depth + 1) }
}
func fail(_ message: String) -> Never {
    print("::error::\(message)")
    (value(app, kAXWindowsAttribute) as? [AXUIElement])?.forEach { dump($0) }
    exit(1)
}
func expect(_ condition: Bool, _ message: String) { if !condition { fail(message) } }
func wait<T>(_ message: String, _ body: () -> T?) -> T {
    let deadline = Date() + 8
    while Date() < deadline {
        if let found = body() { return found }
        usleep(100_000)
    }
    fail("Timed out: \(message)")
}
func menu(_ path: String...) {
    guard var element = value(app, kAXMenuBarAttribute) as! AXUIElement? else { fail("No menu bar") }
    for title in path {
        guard let next = all(element, { text($0) == title && role($0).hasPrefix("AXMenu") && role($0) != kAXMenuRole }).first else {
            fail("No menu item \(title)")
        }
        element = next
    }
    expect(AXUIElementPerformAction(element, kAXPressAction as CFString) == .success, "Could not press \(path)")
}
func board(_ prefix: String) -> AXUIElement? {
    (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).flatMap {
        all($0) { text($0).hasPrefix(prefix) }
    }.first
}
func isSquare(_ element: AXUIElement) -> Bool {
    text(element).range(of: "^[a-h][1-8], ", options: .regularExpression) != nil
}
func key(_ code: CGKeyCode, flags: CGEventFlags = []) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.postToPid(pid)
    }
    usleep(300_000)
}

// Reuse the same AX client in both window sizes on the disposable Mac runner.
if let capture = ProcessInfo.processInfo.environment["EPSILON_MATCH_CAPTURE"],
   let region = ProcessInfo.processInfo.environment["EPSILON_MATCH_REGION"] {
    func snapshot(_ name: String) throws {
        usleep(400_000)
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        tool.arguments = ["-x", "-R", region, "\(capture)-\(name).png"]
        try tool.run()
        tool.waitUntilExit()
        expect(tool.terminationStatus == 0, "Failed to capture \(name)")
    }
    menu("Game", "Computer vs Computer…")
    let download = wait("Download Engines button") { board("Download Engines") }
    expect(role(download) == kAXButtonRole, "Downloads must be a button")
    _ = wait("Elo control") { board("Epsilon Elo limit") }
    _ = wait("uncalibrated rating explanation") { board("Approximate, uncalibrated") }
    try snapshot("match")
    expect(AXUIElementPerformAction(download, kAXPressAction as CFString) == .success, "Cannot open downloads")
    _ = wait("Stockfish installer") { board("Install Stockfish") }
    _ = wait("White assignment") { board("Use for White") }
    _ = wait("Black assignment") { board("Use for Black") }
    try snapshot("downloads")
    key(53)
    _ = wait("Escape closes downloads") { board("Use for White") == nil && board("Download Engines") != nil ? true : nil }
    key(53)
    _ = wait("Escape closes match") { board("Download Engines") == nil ? true : nil }
    print("Match and downloads accessibility and Escape passed at \(region)")
    exit(0)
}

let readOnly = "Read-only chess board"
let files = Array("abcdefgh")
var orientations: [Bool] = []
for perspective in ["Classic 2D", "Isometric 3D"] {
    menu("View", "Board Perspective", perspective)
    for _ in 0..<2 {
        menu("View", "Flip Board")
        usleep(500_000)
        let live = wait("live board") { board("Chess board, ") }
        let before = all(live, isSquare).map(text)
        menu("Analysis", "Analyze Game…")
        let group = wait("review board") { board(readOnly) }
        let white = text(group).contains("white at bottom")
        orientations.append(white)
        let squares = all(group, isSquare)
        let names = squares.map { String(text($0).prefix(2)) }
        let expected = (0..<8).flatMap { row in
            (0..<8).map { column in white ? "\(files[column])\(8 - row)" : "\(files[7 - column])\(row + 1)" }
        }
        expect(names == expected, "Expected 64 squares in reading order, got \(names)")
        expect(squares.allSatisfy { role($0) == kAXStaticTextRole }, "A review square can be pressed")

        func ply() -> String { board(readOnly).map(text) ?? "" }
        let e4 = { all(wait("review board") { board(readOnly) }, { text($0).hasPrefix("e4, ") })[0] }
        let start = ply()
        var actions: CFArray?
        AXUIElementCopyActionNames(e4(), &actions)
        let listed = actions as? [String] ?? []
        guard let previous = listed.first(where: { $0.contains("Previous ply") }),
              let next = listed.first(where: { $0.contains("Next ply") }) else { fail("Missing seek actions: \(listed)") }
        AXUIElementPerformAction(e4(), previous as CFString)
        let earlier = wait("previous ply") { ply() != start ? ply() : nil }
        AXUIElementPerformAction(e4(), next as CFString)
        _ = wait("next ply") { ply() == start ? true : nil }
        print("\(perspective): \(start) -> \(earlier) -> \(ply())")

        // Keyboard: click to focus, seek and inspect. Return must not play anything.
        var origin = CGPoint.zero, size = CGSize.zero
        let frame = all(group, isSquare)[27]
        AXValueGetValue(value(frame, kAXPositionAttribute) as! AXValue, .cgPoint, &origin)
        AXValueGetValue(value(frame, kAXSizeAttribute) as! AXValue, .cgSize, &size)
        expect(size.width > 20 && size.height > 20, "Review square frames are empty")
        let point = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(50_000)
        }
        usleep(300_000)
        key(33)
        _ = wait("[ to seek back") { ply() == earlier ? true : nil }
        key(124, flags: [.maskNumericPad, .maskSecondaryFn])
        key(36)
        key(30)
        _ = wait("] to seek forward") { ply() == start ? true : nil }
        key(53) // Escape closes the sheet, as it does elsewhere on the Mac.
        _ = wait("review to close") { board(readOnly) == nil ? true : nil }
        let after = all(wait("live board") { board("Chess board, ") }, isSquare).map(text)
        expect(after == before, "Review changed the live board")
    }
}
expect(Set(orientations).count == 2, "Both orientations were not covered")
print("Review accessibility passed")
