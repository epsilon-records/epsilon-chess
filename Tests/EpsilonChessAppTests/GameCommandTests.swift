#if os(macOS)
import AppKit
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class GameCommandTests: XCTestCase {
    private final class RecordingEditor: NSTextView {
        var received: [NSEvent] = []
        override func interpretKeyEvents(_ eventArray: [NSEvent]) {
            received.append(contentsOf: eventArray)
            super.interpretKeyEvents(eventArray)
        }
    }

    @MainActor
    func testEditorReceivesAllHistoryKeyEventsIntact() async throws {
        _ = NSApplication.shared
        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 *").game
        let model = GameModel(competitive: false, record: game)
        model.reviewMove(1)
        let editor = RecordingEditor(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        editor.string = "Position note"
        for step in HistoryStep.allCases {
            let left = step == .start || step == .previous
            let flags: NSEvent.ModifierFlags = step.shortcut.keys.modifiers.contains(.option)
                ? [.command, .option] : [.command]
            let key = String(step.shortcut.keys.key.character)
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: left ? 123 : 124))
            editor.setSelectedRange(NSRange(location: 4, length: 0))
            step.perform(on: model, event: event, responder: editor)
            XCTAssertTrue(editor.received.last === event)
            XCTAssertEqual(model.reviewPly, 1)
        }
        XCTAssertEqual(editor.received.count, 4)
    }

    @MainActor
    func testNoteVoiceAndSheetsSuspendCommandContextUntilDismissed() async {
        let model = GameModel(competitive: false, record: GameRecord())
        var dialogs = GameDialogs()
        var actions: [GameAction] = []
        func context(sheet: Bool = false) -> GameContext? {
            dialogs.context(for: model, sheetOpen: sheet) { actions.append($0) }
        }
        dialogs.positionNote = true
        XCTAssertNil(context())
        dialogs.voiceSettings = true
        dialogs.positionNote = false
        XCTAssertNil(context())
        dialogs.voiceSettings = false
        XCTAssertNil(context(sheet: true))
        context()?.present(.newGame(.black))
        XCTAssertEqual(actions, [.newGame(.black)])
    }

    @MainActor
    func testCancelPreservesGameAndExplorerForEveryReplacement() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 *").game
        let model = GameModel(competitive: false, record: game)
        model.beginOpeningExplorer()
        let before = model.explorerRecord?.moves
        let id = model.gameID
        var prompts = 0
        func cancel() -> Bool { prompts += 1; return false }
        for choice in NewGameChoice.allCases {
            choice.start(on: model, confirm: cancel)
        }
        let branch = SavedAnalysisVariation(id: UUID(), name: "Queen pawn", gameStartFEN: Position.startFEN,
                                            prefixMoves: [], continuationMoves: ["d2d4"], savedAt: Date())
        XCTAssertFalse(branch.promote(on: model, confirm: cancel))
        XCTAssertEqual(prompts, 4)
        XCTAssertEqual(model.gameID, id)
        XCTAssertEqual(model.record.moves, game.moves)
        XCTAssertEqual(model.explorerRecord?.moves, before)
    }

    func testMenuShortcutsAreUniqueAndLeaveStandardKeysAlone() {
        func name(_ keys: KeyboardShortcut) -> String {
            "\(keys.modifiers.rawValue)+\(keys.key.character)"
        }
        let used = GameShortcut.allCases.map { name($0.keys) }
        XCTAssertEqual(Set(used).count, used.count)
        let standard = "qwhm,zxcvafpt".map { name(KeyboardShortcut(KeyEquivalent($0))) } + [
            name(KeyboardShortcut("z", modifiers: [.command, .shift])),
            name(KeyboardShortcut("h", modifiers: [.command, .option])),
            name(KeyboardShortcut("f", modifiers: [.command, .control])),
            name(KeyboardShortcut("v", modifiers: [.command, .option, .shift]))
        ]
        XCTAssertTrue(Set(used).isDisjoint(with: standard))
        XCTAssertEqual(GameShortcut.newWhite.keys.modifiers, .command)
        XCTAssertEqual(GameShortcut.newWhite.keys.key.character, "n")
    }

    @MainActor
    func testHistoryMenuStepsThroughTheGame() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 *").game
        let model = GameModel(competitive: false, record: game)
        func targets() -> [Int?] { HistoryStep.allCases.map { $0.target(in: model) } }
        XCTAssertEqual(targets(), [0, 2, nil, nil])
        HistoryStep.previous.perform(on: model)
        XCTAssertEqual(model.reviewPly, 2)
        XCTAssertEqual(targets(), [0, 1, 3, 3])
        HistoryStep.start.perform(on: model)
        XCTAssertEqual(model.reviewPly, 0)
        XCTAssertEqual(targets(), [nil, nil, 1, 3])
        HistoryStep.next.perform(on: model)
        XCTAssertEqual(model.reviewPly, 1)
        HistoryStep.latest.perform(on: model)
        XCTAssertFalse(model.isReviewing)
        XCTAssertEqual(model.record.moves, game.moves)

        let empty = GameModel(competitive: false, record: GameRecord())
        let live = GameModel(competitive: true, record: game)
        for step in HistoryStep.allCases {
            XCTAssertNil(step.target(in: empty))
            XCTAssertNil(step.target(in: live))
        }
    }

    @MainActor
    func testClaimsRespectTurnReviewCompetitionAndUndo() async throws {
        let game = try PGNImporter.importGame("Nf3 Nf6 Ng1 Ng8 Nf3 Nf6 Ng1 *").game
        let claim = try XCTUnwrap(game.drawClaims.first)
        let competitive = GameModel(competitive: true, record: game, human: .black) { _ in }
        XCTAssertTrue(competitive.availableClaims.isEmpty)
        competitive.claimDraw(claim)
        XCTAssertNil(competitive.result)
        let waiting = GameModel(competitive: false, record: game)
        XCTAssertTrue(waiting.availableClaims.isEmpty)

        let model = GameModel(competitive: false, record: game, human: .black) { _ in }
        let settings = AppSettings.shared
        let previous = settings.allowTakebacks
        let stored = UserDefaults.standard.object(forKey: "allowTakebacks")
        defer {
            settings.allowTakebacks = previous
            UserDefaults.standard.set(stored, forKey: "allowTakebacks")
        }
        settings.allowTakebacks = true
        model.reviewMove(2)
        XCTAssertTrue(model.availableClaims.isEmpty)
        model.claimDraw(claim)
        XCTAssertNil(model.result)
        model.reviewMove(nil)
        XCTAssertEqual(model.availableClaims, [claim])
        model.claimDraw(claim)
        XCTAssertEqual(model.result?.kind, "threefoldRepetition")
        XCTAssertFalse(model.isHumanTurn)
        model.undo()
        XCTAssertEqual(model.record.moves.count, 7)
        XCTAssertEqual(model.availableClaims, [claim])
    }

    @MainActor
    func testTimedLocalIntentionStopsClockWithoutIncrement() async throws {
        let settings = AppSettings.shared
        let saved = (settings.timeControlCode, settings.soundsEnabled, settings.liveQuality, settings.learnOpeningMoves)
        let keys = ["timeControl", "soundsEnabled", "liveQuality", "learnOpeningMoves"]
        let raw = keys.map { UserDefaults.standard.object(forKey: $0) }
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        defer {
            settings.timeControl = nil
            model.newLocalGame()
            (settings.timeControlCode, settings.soundsEnabled, settings.liveQuality, settings.learnOpeningMoves) = saved
            for (key, value) in zip(keys, raw) { UserDefaults.standard.set(value, forKey: key) }
        }
        settings.soundsEnabled = false
        settings.liveQuality = false
        settings.learnOpeningMoves = false
        settings.timeControl = TimeControl(minutes: 5, increment: 10)
        model.newLocalGame()
        for uci in ["g1f3", "g8f6", "f3g1", "f6g8", "g1f3", "g8f6", "f3g1"] {
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci }))
        }
        XCTAssertTrue(model.clockRunning(.black))
        let before = try XCTUnwrap(model.timeLeft(.black))
        model.claimDraw(try XCTUnwrap(model.availableClaims.first))
        XCTAssertEqual(model.result?.kind, "threefoldRepetition")
        XCTAssertFalse(model.canUndo)
        XCTAssertFalse(model.clockRunning(.black))
        XCTAssertLessThanOrEqual(try XCTUnwrap(model.timeLeft(.black)), before)
        XCTAssertEqual(model.record.moves.count, 7)
    }

    @MainActor
    func testOldMatchRepetitionIsNotReopenedAsTimeout() async throws {
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        let entry = ArchivedGame(id: UUID().uuidString, playedAt: Date(),
                                 result: "Draw by threefold repetition.", timeControl: nil,
                                 pgn: "Nf3 Nf6 Ng1 Ng8 Nf3 Nf6 Ng1 Ng8 1/2-1/2")
        model.loadArchivedGame(entry)
        XCTAssertEqual(model.result?.kind, "threefoldRepetition")
        XCTAssertNil(model.flaggedColor)
    }

    @MainActor
    func testTimedTakebacksStayDisabledAfterResignation() async throws {
        let settings = AppSettings.shared
        let saved = (settings.allowTakebacks, settings.timeControlCode,
                     settings.learnOpeningMoves, settings.soundsEnabled)
        defer {
            (settings.allowTakebacks, settings.timeControlCode,
             settings.learnOpeningMoves, settings.soundsEnabled) = saved
        }
        settings.allowTakebacks = true
        settings.learnOpeningMoves = false
        settings.soundsEnabled = false
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        for timed in [true, false] {
            settings.timeControl = timed ? TimeControl(minutes: 5) : nil
            model.newLocalGame()
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e2e4" }))
            XCTAssertEqual(model.canUndo, !timed)
            model.resign()
            XCTAssertNotNil(model.result)
            // Changing the next game's preference cannot change the active clock.
            settings.timeControl = timed ? nil : TimeControl(minutes: 5)
            XCTAssertEqual(model.canUndo, !timed)
            model.undo()
            XCTAssertEqual(model.result != nil, timed)
            XCTAssertEqual(model.record.moves.count, 1)
        }
    }

    @MainActor
    func testAnnotationActivationDoesNotPlayLegalMove() async throws {
        let defaults = UserDefaults.standard
        let saved = defaults.data(forKey: "boardAnnotations.v1")
        defer { defaults.set(saved, forKey: "boardAnnotations.v1") }
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        let from = try XCTUnwrap(Sq.parse("e2"))
        let to = try XCTUnwrap(Sq.parse("e4"))
        var tool = BoardTool.move
        tool.activate(from, on: model)
        XCTAssertEqual(model.selected, from)
        tool = .highlight
        tool.activate(to, on: model)
        XCTAssertTrue(model.annotationSquares.contains(to))
        tool = .arrow(from: nil)
        tool.activate(from, on: model)
        XCTAssertEqual(tool.arrowStart, from)
        tool.activate(to, on: model)
        XCTAssertNil(tool.arrowStart)
        XCTAssertEqual(model.annotationArrows, [BoardAnnotationArrow(from: from, to: to)])
        tool.activate(from, on: model)
        tool.activate(from, on: model)
        XCTAssertTrue(model.annotationArrows.isEmpty)
        XCTAssertTrue(model.record.moves.isEmpty)
        XCTAssertNil(model.pendingMove)
        XCTAssertEqual(model.selected, from)
    }

    @MainActor
    func testAnalysisAvailability() async throws {
        let active = try PGNImporter.importGame("1. e4 e5 *").game
        let live = GameModel(competitive: true, record: active)
        XCTAssertFalse(live.canRequestHint)
        XCTAssertFalse(live.canOpenAnalysis)
        live.startAnalysis()
        XCTAssertFalse(live.isAnalyzing)

        let local = GameModel(competitive: false, record: active)
        XCTAssertTrue(local.canRequestHint)
        XCTAssertTrue(local.canOpenAnalysis)
        local.reviewMove(1)
        XCTAssertFalse(local.canRequestHint)
        XCTAssertTrue(local.canOpenAnalysis)
        XCTAssertFalse(local.canResign)

        let completed = try PGNImporter.importGame("1. f3 e5 2. g4 Qh4# 0-1").game
        XCTAssertTrue(GameModel(competitive: true, record: completed).canOpenAnalysis)
    }

    @MainActor
    private func withAnnotations(_ test: @MainActor () async throws -> Void) async rethrows {
        let saved = UserDefaults.standard.data(forKey: "boardAnnotations.v1")
        defer { UserDefaults.standard.set(saved, forKey: "boardAnnotations.v1") }
        UserDefaults.standard.removeObject(forKey: "boardAnnotations.v1")
        try await test()
    }

    @MainActor
    func testClearingMarksIsScopedKeepsTheNoteAndUndoes() async throws {
        try await withAnnotations {
            let arrow = BoardAnnotationArrow(from: 12, to: 28)
            for competitive in [false, true] {
                UserDefaults.standard.removeObject(forKey: "boardAnnotations.v1")
                let model = GameModel(competitive: competitive, record: GameRecord(), human: .black) { _ in }
                model.tap(Sq.parse("e7")!)
                model.tap(Sq.parse("e5")!)
                let premove = model.premove
                XCTAssertFalse(model.canUndoAnnotation)
                for command in AnnotationCommand.allCases { XCTAssertFalse(command.isAvailable(on: model)) }
                model.addAnnotationArrow(from: 12, to: 28)
                model.toggleAnnotationSquare(28)
                model.setAnnotationNote("Center")

                AnnotationCommand.clearArrows.perform(on: model)
                XCTAssertEqual(model.annotationArrows, [])
                XCTAssertEqual(model.annotationSquares, [28])
                model.undoAnnotation()
                AnnotationCommand.clearHighlights.perform(on: model)
                XCTAssertEqual(model.annotationArrows, [arrow])
                XCTAssertEqual(model.annotationSquares, [])
                model.undoAnnotation()
                AnnotationCommand.clearMarks.perform(on: model)
                XCTAssertTrue(model.annotationArrows.isEmpty && model.annotationSquares.isEmpty)
                XCTAssertEqual(model.annotationNote, "Center")
                // Clearing nothing must not use up an undo step.
                model.clearPositionAnnotations()
                model.removeAnnotationArrows(from: 12)
                AnnotationCommand.undo.perform(on: model)
                XCTAssertEqual(model.annotationArrows, [arrow])
                XCTAssertEqual(model.annotationSquares, [28])
                for _ in 0..<2 { model.undoAnnotation() }
                XCTAssertTrue(model.annotationArrows.isEmpty && model.annotationSquares.isEmpty)
                XCTAssertEqual(model.annotationNote, "Center")
                XCTAssertFalse(model.canUndoAnnotation)
                model.undoAnnotation()
                XCTAssertNotNil(premove)
                XCTAssertEqual(model.premove, premove)
                XCTAssertTrue(model.record.moves.isEmpty)
            }
        }
    }

    @MainActor
    func testAnnotationUndoPreservesLatestNote() async throws {
        try await withAnnotations {
            let model = GameModel(competitive: false, record: GameRecord())
            model.toggleAnnotationSquare(28)
            let note = String(repeating: "Protect the center. ", count: 40)
            model.setAnnotationNote(note)
            AnnotationCommand.undo.perform(on: model)
            XCTAssertTrue(model.annotationSquares.isEmpty)
            XCTAssertEqual(model.annotationNote, note)
            XCTAssertFalse(model.canUndoAnnotation)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).annotationNote, note)
        }
    }

    @MainActor
    func testAnnotationUndoResetsOnNewGame() async throws {
        try await withAnnotations {
            let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
            model.toggleAnnotationSquare(28)
            XCTAssertTrue(model.canUndoAnnotation)
            model.newLocalGame()
            XCTAssertFalse(model.canUndoAnnotation)
            model.undoAnnotation()
            XCTAssertEqual(model.annotationSquares, [28])
        }
    }

    @MainActor
    func testAnnotationUndoStaysWithItsPosition() async throws {
        try await withAnnotations {
            let game = try PGNImporter.importGame("1. e4 e5 *").game
            let model = GameModel(competitive: false, record: game)
            model.toggleAnnotationSquare(1)
            model.reviewMove(1)
            XCTAssertFalse(model.canUndoAnnotation)
            model.undoAnnotation()
            model.toggleAnnotationSquare(2)
            model.reviewMove(nil)
            XCTAssertTrue(model.canUndoAnnotation)
            model.undoAnnotation()
            XCTAssertTrue(model.annotationSquares.isEmpty)
            model.reviewMove(1)
            XCTAssertEqual(model.annotationSquares, [2])
            XCTAssertEqual(model.record.moves.map(\.uci), game.moves.map(\.uci))
            model.reviewMove(nil)
            XCTAssertTrue(model.annotationSquares.isEmpty)
            XCTAssertFalse(model.canUndoAnnotation)
        }
    }

    @MainActor
    func testBoardKeysScopeClearingAndUndo() async throws {
        try await withAnnotations {
            let settings = AppSettings.shared
            let previous = settings.boardPerspective
            defer { settings.boardPerspective = previous }
            for perspective in [BoardPerspective.flat, .isometric] {
                settings.boardPerspective = perspective
                UserDefaults.standard.removeObject(forKey: "boardAnnotations.v1")
                let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
                model.addAnnotationArrow(from: 12, to: 28)
                model.toggleAnnotationSquare(28)
                model.setAnnotationNote("Center")
                let host = BoardHost(BoardView(model: model), size: CGSize(width: 324, height: 324 + BoardView.toolbarHeight))
                defer { host.close() }
                try await host.settle()
                host.press("\t", keyCode: 48)
                try await host.settle()
                @MainActor func press(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async throws {
                    host.press(key, keyCode: code, flags: flags)
                    try await host.settle()
                }
                try await press("A", 0, .shift)
                XCTAssertTrue(model.annotationArrows.isEmpty)
                XCTAssertEqual(model.annotationSquares, [28])
                try await press("u", 32)
                XCTAssertEqual(model.annotationArrows.count, 1)
                try await press("H", 4, .shift)
                XCTAssertTrue(model.annotationSquares.isEmpty)
                XCTAssertEqual(model.annotationArrows.count, 1)
                try await press("c", 8)
                XCTAssertTrue(model.annotationArrows.isEmpty)
                XCTAssertEqual(model.annotationNote, "Center")
                // Caps Lock marks a square. It does not clear.
                try await press("H", 4, .capsLock)
                XCTAssertEqual(model.annotationSquares, [0])
                XCTAssertTrue(model.record.moves.isEmpty)
                XCTAssertNil(model.selected)
            }
        }
    }
}
#endif
