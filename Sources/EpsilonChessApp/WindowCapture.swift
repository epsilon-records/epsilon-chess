#if os(macOS) && DEBUG
import AppKit
import SceneKit
import ChessCore

/// An explicit view takes precedence over the cinematic capture shortcut.
/// Never inherit a board saved by an earlier test on the runner.
func capturePerspective(in environment: [String: String]) -> BoardPerspective {
    if let view = environment["EPSILON_CAPTURE_VIEW"] {
        return BoardPerspective(rawValue: view) ?? .flat
    }
    return environment["EPSILON_CAPTURE_3D"] == "1" ? .cinematic : .flat
}

/// Used only by the disposable macOS validation runner. Exercise the same
/// window, local game, clocks and Game submenu as an interactive session.
@MainActor
func prepareWindowCapture(model: GameModel) {
    let environment = ProcessInfo.processInfo.environment
    guard environment["GITHUB_ACTIONS"] == "true",
          let marker = environment["EPSILON_CAPTURE_MARKER"] else { return }
    // A temporary display mode is owned by the process that sets it.
    // Keep it active through both captures, then let macOS restore it on exit.
    let display = CGMainDisplayID()
    let modes = CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? []
    let candidates = modes.filter {
        $0.width >= 1280 && $0.height >= 920 && $0.pixelWidth == $0.width
    }.sorted { $0.width * $0.height < $1.width * $1.height }
    for mode in candidates {
        if CGDisplaySetDisplayMode(display, mode, nil) == .success { break }
    }
    let compact = environment["EPSILON_CAPTURE_SIZE"] == "960"
    let review = environment["EPSILON_CAPTURE_REVIEW"] == "1"
    AppSettings.shared.appTheme = .neobrutalism
    let perspective = capturePerspective(in: environment)
    AppSettings.shared.boardPerspective = perspective
    AppSettings.shared.appearanceMode = compact != review ? .dark : .light
    let reasoning = environment["EPSILON_CAPTURE_REASONING"] == "1"
    if reasoning {
        if compact { model.reasoningSide = .black }
        let settings = AppSettings.shared
        settings.engineChoice = .epsilon
        settings.thinkingTime = 0.5
        settings.learnOpeningMoves = false
        settings.useOpeningBook = false
        settings.showExplanations = true
        model.preferredTimeControl = nil
        model.newGame(as: .black)
    } else if let fan = environment["EPSILON_CAPTURE_FAN"] {
        HistoryCapture.prepareCaptures(model, review: fan == "review")
    } else if HistoryCapture.enabled {
        HistoryCapture.prepare(model)
    } else {
        model.preferredTimeControl = compact ? TimeControl(minutes: 180, increment: 180) : TimeControl(minutes: 5)
        model.newLocalGame()
        for uci in ["e2e4", "e7e5", "g1f3", "b8c6", "f3e5", "c6e5"] {
            guard let move = model.position.legalMoves().first(where: { $0.uci == uci }) else { return }
            model.play(move)
        }
        // Switching positions reloads annotations, so select the capture ply first.
        if review {
            model.reviewMove(4)
            precondition(model.reviewPly == 4, "Expected the fourth ply in the review capture")
        }
        // Show the annotation toolbar at both window sizes.
        model.clearPositionAnnotations()
        model.addAnnotationArrow(from: Sq.parse("d2")!, to: Sq.parse("d4")!)
        model.toggleAnnotationSquare(Sq.parse("f7")!)
    }
    if perspective == .cinematic && environment["EPSILON_CAPTURE_3D"] == "1" {
        model.clearPositionAnnotations()
        model.flipped = compact
        model.toggleAnnotationSquare(Sq.parse("d4")!)
        model.addAnnotationArrow(from: Sq.parse("d2")!, to: Sq.parse("d4")!)
    }
    Task { @MainActor in
        if reasoning {
            let deadline = ContinuousClock.now + .seconds(15)
            while model.isThinking && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let choice = model.lastChoice, choice.decision.source != .book,
                  choice.decision.evaluation != nil, choice.decision.move == model.lastMove else {
                fatalError("Expected a recorded, searched engine move for the reasoning screenshot")
            }
            if compact { try await verifyTakebackShortcuts(model) }
        }
        if environment["EPSILON_CAPTURE_GM"] == "keyboard" {
            model.gm.captureEngineOnly = true
            model.gm.setup.configureFixture(tier: .medium)
            model.gm.expanded = true
        }
        if environment["EPSILON_CAPTURE_GM"] == "1" {
            model.gm.expanded = true
            model.gm.draft = "What is the plan here?"
            model.gm.ask(model, engineOnly: true)
            while model.gm.busy { try await Task.sleep(for: .milliseconds(50)) }
        }
        try await Task.sleep(for: .seconds(1))
        guard let window = NSApp.mainWindow else { return }
        let tall = environment["EPSILON_CAPTURE_TALL"] == "1"
        let size = NSSize(width: compact ? 960 : 1240, height: compact && !tall ? 700 : 820)
        guard let desktop = window.screen?.visibleFrame,
              desktop.width >= size.width, desktop.height >= size.height else {
            fatalError("Capture desktop is too small: \(CGDisplayBounds(display))")
        }
        let origin = NSPoint(x: floor(desktop.midX - size.width / 2),
                             y: floor(desktop.midY - size.height / 2))
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        if HistoryCapture.enabled {
            try await Task.sleep(for: .milliseconds(300))
            HistoryCapture.stepBack(in: window, model: model)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard let menu = NSApp.mainMenu?.item(withTitle: "Game")?.submenu else { return }
            guard let screen = window.screen else { return }
            if perspective != .flat {
                checkSceneLayout(in: window, whiteAtBottom: model.whiteAtBottom)
            }
            let frame = window.frame
            let region = [frame.minX, screen.frame.maxY - frame.maxY, frame.width, frame.height]
                .map { String(Int($0)) }.joined(separator: ",")
            // Record the menu bar SwiftUI actually built, for the capture script to check.
            try? menuOutline(NSApp.mainMenu).write(toFile: marker + ".menus", atomically: true, encoding: .utf8)
            let metadata = "\(window.windowNumber) \(region) \(screen.frame.contains(frame))\n"
            try? metadata.write(toFile: marker, atomically: true, encoding: .utf8)
            waitForGameCapture(menu: menu, frame: frame, marker: marker)
        }
    }
}

/// Exercise the resized SceneKit viewport and the same tile-plane picker as annotation input.
@MainActor
private func checkSceneLayout(in window: NSWindow, whiteAtBottom: Bool) {
    func scene(in view: NSView) -> SCNView? {
        if let board = view as? SCNView { return board }
        for child in view.subviews {
            if let board = scene(in: child) { return board }
        }
        return nil
    }
    guard let root = window.contentView, let board = scene(in: root) else {
        fatalError("Missing SceneKit board")
    }
    let frame = board.convert(board.bounds, to: root)
    let bottom = root.isFlipped ? root.bounds.maxY - frame.maxY : frame.minY - root.bounds.minY
    precondition(abs(bottom) <= 1 && abs(frame.width - frame.height) <= 1, "Board frame: \(frame)")
    for row in 0..<8 {
        for column in 0..<8 {
            let p = board.projectPoint(SCNVector3(Float(column) - 3.5, 0.06, Float(row) - 3.5))
            precondition(board.bounds.contains(CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))))
            let hit = BoardProjection.annotationSquare(
                near: board.unprojectPoint(SCNVector3(p.x, p.y, 0)),
                far: board.unprojectPoint(SCNVector3(p.x, p.y, 1)), whiteAtBottom: whiteAtBottom)
            precondition(hit == BoardCoordinates.square(row: row, column: column, whiteAtBottom: whiteAtBottom))
        }
    }
}

/// One "Menu > Item [modifiers+key]" line per item. Modifiers are ^ control, ~ option, $ shift, @ command.
@MainActor
private func menuOutline(_ menu: NSMenu?, path: String = "") -> String {
    guard let menu else { return "" }
    menu.update()
    return menu.items.filter { !$0.isSeparatorItem }.map { item in
        let flags = item.keyEquivalentModifierMask
        // AppKit also writes Shift as an uppercase key.
        let shifted = flags.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased()
        let modifiers = (flags.contains(.control) ? "^" : "") + (flags.contains(.option) ? "~" : "")
            + (shifted ? "$" : "") + (flags.contains(.command) ? "@" : "")
        let key = item.keyEquivalent.lowercased().unicodeScalars.map { $0.isASCII ? String($0) : String($0.value, radix: 16) }.joined()
        let line = path + item.title + (key.isEmpty ? "" : " [\(modifiers)\(key)]") + "\n"
        return line + menuOutline(item.submenu, path: path + item.title + " > ")
    }.joined()
}

@MainActor
private func waitForGameCapture(menu: NSMenu, frame: NSRect, marker: String) {
    guard FileManager.default.fileExists(atPath: marker + ".open") else {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            waitForGameCapture(menu: menu, frame: frame, marker: marker)
        }
        return
    }

    let observer = NotificationCenter.default.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: menu, queue: .main
    ) { _ in
        FileManager.default.createFile(atPath: marker + ".tracking", contents: nil)
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    // Keep the entire popup inside the window-only screenshot region.
    menu.popUp(positioning: nil, at: NSPoint(x: frame.minX + 220, y: frame.maxY - 28), in: nil)
}
#endif
