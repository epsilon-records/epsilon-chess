// Drives a running Epsilon Chess through the macOS accessibility API, the same
// interface VoiceOver reads. It does not test speech or VoiceOver's own cursor.
// Usage: swift scripts/check-review-accessibility.swift PID. Needs Accessibility permission.
import Foundation

// Run these controls on every Mac check, or run this file directly on Linux.
typealias CoachingLabel = (identifier: String, text: String)

func completedSubmission(_ labels: [CoachingLabel], expected: String, excluding prior: Set<String>) -> String? {
    let prefix = "gm.question."
    let questions = Set(labels.compactMap { label -> String? in
        guard label.identifier.hasPrefix(prefix), label.text == expected,
              !prior.contains(label.identifier) else { return nil }
        return String(label.identifier.dropFirst(prefix.count))
    })
    guard questions.count == 1, let id = questions.first, UUID(uuidString: id) != nil else { return nil }
    let statuses = labels.filter { $0.identifier == "gm.status." + id }
    guard !statuses.isEmpty, statuses.allSatisfy({ $0.text.hasPrefix("Local engine only.") }) else { return nil }
    return prefix + id
}

func checkSubmissionControls() {
    let old = UUID().uuidString, new = UUID().uuidString
    let completed = "Local engine only. I can’t verify a broader plan."
    let plan: [CoachingLabel] = [("gm.question." + old, "plan"), ("gm.status." + old, completed)]
    let pending = plan + [("gm.question." + new, "why")] + plan
    let failed = pending + [("gm.status." + new, "Answer interrupted.")]
    let success = [("gm.status." + new, completed)] + pending
    let prior = Set(plan.map { $0.identifier })
    precondition(completedSubmission(pending, expected: "why", excluding: prior) == nil)
    precondition(completedSubmission(failed, expected: "why", excluding: prior) == nil)
    precondition(completedSubmission(success, expected: "plan", excluding: prior) == nil)
    precondition(completedSubmission(success, expected: "why", excluding: prior) == "gm.question." + new)
    let repeated = plan + [("gm.status." + new, completed), ("gm.question." + new, "plan")]
    precondition(completedSubmission(repeated, expected: "plan", excluding: prior) == "gm.question." + new)
    print("Coaching turn identity controls passed")
}
checkSubmissionControls()

#if os(macOS)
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
func center(_ element: AXUIElement) -> CGPoint {
    var origin = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(value(element, kAXPositionAttribute) as! AXValue, .cgPoint, &origin)
    AXValueGetValue(value(element, kAXSizeAttribute) as! AXValue, .cgSize, &size)
    expect(size.width > 20 && size.height > 20, "\(text(element)) has no usable frame")
    return CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
}
func click(_ point: CGPoint, flags: CGEventFlags = []) {
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        usleep(50_000)
    }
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

func button(_ name: String) -> AXUIElement? {
    (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).flatMap { window in
        all(window) { role($0) == kAXButtonRole && text($0) == name }
    }.first
}
func liveSquare(_ name: String) -> String {
    board("Chess board, ").flatMap { all($0) { text($0).hasPrefix(name + ", ") }.first }.map(text) ?? ""
}
/// Open menus that do not belong to the menu bar.
func contextMenus() -> [AXUIElement] {
    func search(_ element: AXUIElement) -> [AXUIElement] {
        if role(element) == kAXMenuRole { return [element] }
        if role(element) == kAXMenuBarRole { return [] }
        return children(element).flatMap(search)
    }
    return search(app)
}
/// The capture game starts with an arrow from d2 to d4 and f7 highlighted.
func checkAnnotations(flat: Bool) {
    func press(_ name: String) {
        guard let element = button(name) else { fail("No \(name) button") }
        expect(value(element, kAXEnabledAttribute) as? Bool == true, "\(name) is disabled")
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }
    func marks(_ arrow: Bool, _ highlight: Bool, _ step: String) {
        _ = wait(step) {
            liveSquare("d2").hasSuffix(", arrow to d4") == arrow && liveSquare("f7").hasSuffix(", highlighted") == highlight ? true : nil
        }
    }
    marks(true, true, "initial marks")
    press("Clear Arrows"); marks(false, true, "only arrows cleared")
    press("Undo Annotation"); marks(true, true, "arrows restored")
    press("Clear Highlights"); marks(true, false, "only highlights cleared")
    press("Undo Annotation"); marks(true, true, "highlights restored")
    press("Clear Arrows and Highlights"); marks(false, false, "all marks cleared")
    press("Undo Annotation"); marks(true, true, "all marks restored")

    // Control-click opens the board menu without selecting or marking the square.
    func choose(_ title: String, at square: String) {
        guard let element = board("Chess board, ").flatMap({ all($0) { text($0).hasPrefix(square + ", ") }.first }) else { fail("No \(square)") }
        click(center(element), flags: .maskControl)
        let item = wait("menu item \(title)") {
            contextMenus().flatMap { all($0) { role($0) == kAXMenuItemRole && text($0) == title } }.first
        }
        AXUIElementPerformAction(item, kAXPressAction as CFString)
        _ = wait("menu to close") { contextMenus().isEmpty ? true : nil }
    }
    if flat {
        choose("Highlight h5", at: "h5")
        _ = wait("context highlight") { liveSquare("h5").hasSuffix(", highlighted") ? true : nil }
        choose("Undo Annotation", at: "a4")
        _ = wait("context undo") { liveSquare("h5").hasSuffix(", empty") ? true : nil }
    } else {
        // Central accessibility cells fall on the projected board, though the
        // exact square differs. Exercise position-wide commands in the 3D menu.
        choose("Clear Arrows", at: "e4")
        marks(false, true, "3D context clear")
        choose("Undo Annotation", at: "e4")
        marks(true, true, "3D context undo")
    }
    menu("Game", "Annotate", "Clear Arrows"); marks(false, true, "arrows cleared from the menu bar")
    menu("Game", "Annotate", "Undo Annotation"); marks(true, true, "arrows restored from the menu bar")
}

let readOnly = "Read-only chess board"
let files = Array("abcdefgh")
var orientations: [Bool] = []
for perspective in ["Classic 2D", "3D"] {
    menu("View", "Board Perspective", perspective)
    for _ in 0..<2 {
        menu("View", "Flip Board")
        usleep(500_000)
        let live = wait("live board") { board("Chess board, \(perspective) perspective") }
        let before = all(live, isSquare).map(text)
        checkAnnotations(flat: perspective == "Classic 2D")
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
        click(center(all(group, isSquare)[27]))
        usleep(300_000)
        key(33)
        _ = wait("[ to seek back") { ply() == earlier ? true : nil }
        key(124, flags: [.maskNumericPad, .maskSecondaryFn])
        key(36)
        key(30)
        _ = wait("] to seek forward") { ply() == start ? true : nil }
        key(53) // Escape closes the sheet, as it does elsewhere on the Mac.
        _ = wait("review to close") { board(readOnly) == nil ? true : nil }
        let after = all(wait("live board") { board("Chess board, \(perspective) perspective") }, isSquare).map(text)
        expect(after == before, "Review changed the live board")
    }
}
expect(Set(orientations).count == 2, "Both orientations were not covered")
print("Review and annotation accessibility passed")

// The debug fixture forces local evidence for both submissions.
func windows() -> [AXUIElement] {
    value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
}
func coachingLabels(_ root: AXUIElement) -> [CoachingLabel] {
    all(root) { role($0) == kAXStaticTextRole }.compactMap { item in
        guard let id = value(item, kAXIdentifierAttribute) as? String, id.hasPrefix("gm.") else { return nil }
        return (id, text(item))
    }
}

func checkSetupConsent(_ root: AXUIElement) {
    func setupButton(_ identifier: String) -> AXUIElement {
        wait(identifier) {
            all(root) { role($0) == kAXButtonRole && value($0, kAXIdentifierAttribute) as? String == identifier }.first
        }
    }
    let enable = setupButton("gm.enable")
    expect(text(enable).contains("Enable AI Coaching"), "Missing coaching action label")
    expect(AXUIElementPerformAction(enable, kAXPressAction as CFString) == .success, "Cannot review AI setup")
    _ = setupButton("gm.approve")
    _ = wait("9B model and disk requirements") {
        let labels = all(root) { role($0) == kAXStaticTextRole }.map(text).joined(separator: " ")
        return labels.contains("Qwen 3.5 · 9B") && labels.contains("About 8 GB")
            && labels.contains("12 GB required") ? true : nil
    }
    expect(AXUIElementPerformAction(setupButton("gm.decline"), kAXPressAction as CFString) == .success,
           "Cannot decline setup")
    _ = setupButton("gm.enable")
    expect(all(root) { value($0, kAXIdentifierAttribute) as? String == "gm.approve" }.isEmpty,
           "Consent controls remained after declining setup")
    print("AI coaching setup consent and decline passed")
}

func askWithKeyboard(_ root: AXUIElement, keys: [CGKeyCode], expected: String) -> String {
    _ = wait("engine-only opt-out") {
        all(root) { value($0, kAXIdentifierAttribute) as? String == "gm.engineOnly" }.first
    }
    expect(all(root) { ["Provider", "Model", "Refresh local models"].contains(text($0)) }.isEmpty,
           "Unexpected coaching selection control")
    checkSetupConsent(root)
    let field = wait("coaching question field") {
        all(root) { item in
            [kAXTextAreaRole, kAXTextFieldRole].contains(role(item)) &&
                (text(item) == "Ask about this position" ||
                 value(item, kAXPlaceholderValueAttribute) as? String == "Ask about this position")
        }.first
    }
    expect(AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
           "Cannot focus the coaching field")
    usleep(300_000)
    for code in keys { key(code) }
    _ = wait("typed question") {
        value(field, kAXValueAttribute) as? String == expected ? true : nil
    }
    // Exclude existing questions even if the same text is submitted twice.
    let prior = Set(coachingLabels(root).map { $0.identifier })
    key(36, flags: .maskCommand)
    return wait("Command-Return to complete a new answer for \(expected)") {
        completedSubmission(coachingLabels(root), expected: expected, excluding: prior)
    }
}

let liveBefore = all(wait("live board") { board("Chess board, ") }, isSquare).map(text)
let window = wait("game window") { windows().first { !all($0, { text($0).hasPrefix("Chess board, ") }).isEmpty } }
let planID = askWithKeyboard(window, keys: [35, 37, 0, 45], expected: "plan")
let preview = wait("evidence move button") {
    all(window) { text($0).hasPrefix("Show ") && text($0).hasSuffix(" on board") }.first
}
expect(role(preview) == kAXButtonRole, "Evidence move is not a button")
expect(AXUIElementPerformAction(preview, kAXPressAction as CFString) == .success, "Cannot open preview")
let closePreview = wait("preview to open") { board("Close preview") }
_ = wait("highlighted origin and destination") {
    // Preview cells are text. Live board buttons can also be highlighted (f7 in this fixture).
    let squares = windows().flatMap { window in
        all(window) { role($0) == kAXStaticTextRole && isSquare($0) && text($0).hasSuffix(", highlighted") }
    }
    return Set(squares.map(text)).count == 2 ? true : nil
}
expect(AXUIElementPerformAction(closePreview, kAXPressAction as CFString) == .success, "Cannot close preview")
_ = wait("preview to close") { board("Close preview") == nil ? true : nil }
expect(all(wait("live board") { board("Chess board, ") }, isSquare).map(text) == liveBefore,
       "Coaching changed the live board")

menu("Analysis", "Analyze Game…")
let sheet = wait("analysis sheet") {
    windows().flatMap { all($0) { role($0) == kAXSheetRole } }.first
}
let reviewBefore = text(wait("review board") { board(readOnly) })
let whyID = askWithKeyboard(sheet, keys: [13, 4, 16], expected: "why")
expect(whyID != planID, "Review reused the live coaching turn")
expect(board(readOnly).map(text) == reviewBefore, "Coaching changed the analysis board")
print("Coaching keyboard submission in play and review, evidence preview and highlights passed")
#endif
