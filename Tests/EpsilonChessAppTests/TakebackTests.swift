#if os(macOS)
import AppKit
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class TakebackTests: XCTestCase {
    /// Records each requested reply, so a test decides when the computer moves.
    @MainActor
    private final class Replies { var pending: [GameModel.ReplyHandler] = [] }

    @MainActor
    private func withSettings(_ control: TimeControl?, _ test: @MainActor () async throws -> Void) async rethrows {
        let settings = AppSettings.shared
        let defaults = UserDefaults.standard
        let keys = [
            "allowTakebacks", "timeControl", "soundsEnabled", "liveQuality", "learnOpeningMoves",
            "confirmMove", "automaticCommentary", "boardAnnotations.v1",
        ]
        let raw = keys.map { defaults.object(forKey: $0) }
        let saved = (
            settings.allowTakebacks, settings.timeControlCode, settings.soundsEnabled,
            settings.liveQuality, settings.learnOpeningMoves, settings.confirmMove
        )
        defer {
            (
                settings.allowTakebacks, settings.timeControlCode, settings.soundsEnabled,
                settings.liveQuality, settings.learnOpeningMoves, settings.confirmMove
            ) = saved
            for (key, value) in zip(keys, raw) { defaults.set(value, forKey: key) }
        }
        settings.allowTakebacks = true
        settings.timeControl = control
        settings.soundsEnabled = false
        settings.liveQuality = false
        settings.learnOpeningMoves = false
        settings.confirmMove = false
        defaults.set(false, forKey: "automaticCommentary")
        defaults.removeObject(forKey: "boardAnnotations.v1")
        try await test()
    }

    @MainActor
    private func game(human: PieceColor, _ replies: Replies) -> GameModel {
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { replies.pending.append($0) }
        model.newGame(as: human)
        return model
    }

    @MainActor
    private func play(_ uci: String, on model: GameModel) throws {
        model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci }, uci))
    }

    @MainActor
    private func reply(_ uci: String, on model: GameModel, _ replies: Replies) throws {
        let move = try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci }, uci)
        let finish = try XCTUnwrap(replies.pending.last)
        finish(
            Decision(
                move: move, san: model.position.san(move), source: .quiet,
                summary: "", notes: [], line: "", evaluation: nil))
    }

    @MainActor
    private func clocks(_ model: GameModel) throws -> [Double] {
        [try XCTUnwrap(model.timeLeft(.white)), try XCTUnwrap(model.timeLeft(.black))]
    }

    /// The ten-second increment separates the turns far more than the time a test takes.
    @MainActor
    private func assertClocks(_ model: GameModel, _ expected: [Double], line: UInt = #line) throws {
        for (left, want) in zip(try clocks(model), expected) { XCTAssertEqual(left, want, accuracy: 3, line: line) }
    }

    @MainActor
    func testTakebacksAreOnUnlessThePlayerTurnsThemOff() async {
        await withSettings(nil) {
            UserDefaults.standard.removeObject(forKey: "allowTakebacks")
            XCTAssertTrue(AppSettings().allowTakebacks)
            UserDefaults.standard.set(false, forKey: "allowTakebacks")
            XCTAssertFalse(AppSettings().allowTakebacks)
        }
    }

    @MainActor
    func testOneUndoRemovesTheReplyAndThePlayersMoveAndRestoresBothClocks() async throws {
        try await withSettings(TimeControl(minutes: 5, increment: 10)) {
            let replies = Replies()
            let model = self.game(human: .white, replies)
            XCTAssertFalse(model.canUndo)
            for (move, answer) in [("e2e4", "e7e5"), ("g1f3", "b8c6"), ("f1b5", "a7a6")] {
                try self.play(move, on: model)
                try self.reply(answer, on: model, replies)
            }
            try self.assertClocks(model, [320, 320])
            XCTAssertNotNil(model.lastDecision)

            model.undo()
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4", "e7e5", "g1f3", "b8c6"])
            XCTAssertTrue(model.isHumanTurn)
            XCTAssertTrue(model.clockRunning(.white))
            XCTAssertNil(model.lastDecision)
            try self.assertClocks(model, [310, 310])
            model.undo()
            try self.assertClocks(model, [300, 300])
            model.undo()
            XCTAssertTrue(model.record.moves.isEmpty)
            XCTAssertFalse(model.clockRunning(.white))
            XCTAssertFalse(model.canUndo)

            for seconds in [300.0, 310, 320] {
                model.redo()
                try self.assertClocks(model, [seconds, seconds])
                XCTAssertTrue(model.isHumanTurn)
            }
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4", "e7e5", "g1f3", "b8c6", "f1b5", "a7a6"])
            XCTAssertNotNil(model.lastDecision)
            XCTAssertTrue(model.clockRunning(.white))
            XCTAssertFalse(model.canRedo)
            XCTAssertEqual(replies.pending.count, 3, "Undo and Redo must not ask for replies already played")

            // A different move starts a new line.
            model.undo()
            try self.play("f1c4", on: model)
            XCTAssertFalse(model.canRedo)
        }
    }

    @MainActor
    func testUndoCancelsTheSearchAndRedoStartsItAgain() async throws {
        for control in [nil, TimeControl(minutes: 5, increment: 10)] {
            try await withSettings(control) {
                let replies = Replies()
                let model = self.game(human: .black, replies)
                XCTAssertTrue(model.isThinking)
                XCTAssertFalse(model.canUndo, "The player has no move to take back")
                try self.reply("e2e4", on: model, replies)
                XCTAssertFalse(model.canUndo, "The computer's first move is not the player's")
                try self.play("e7e5", on: model)
                XCTAssertTrue(model.isThinking)
                let late = try XCTUnwrap(replies.pending.last)
                let knight = try XCTUnwrap(model.position.legalMoves().first { $0.uci == "g1f3" })
                let decision = Decision(
                    move: knight, san: "Nf3", source: .quiet, summary: "", notes: [], line: "", evaluation: nil)

                model.undo()
                XCTAssertFalse(model.isThinking)
                XCTAssertTrue(model.isHumanTurn)
                XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4"])
                late(decision)
                XCTAssertEqual(model.record.moves.count, 1)

                model.redo()
                XCTAssertTrue(model.isThinking)
                XCTAssertEqual(replies.pending.count, 3)
                late(decision)
                XCTAssertEqual(model.record.moves.count, 2)
                replies.pending.last?(decision)
                XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4", "e7e5", "g1f3"])
            }
        }
    }

    @MainActor
    func testTwoPlayerUndoTakesBackOneMove() async throws {
        try await withSettings(TimeControl(minutes: 5, increment: 10)) {
            let model = self.game(human: .white, Replies())
            model.newLocalGame()
            for move in ["e2e4", "e7e5", "g1f3"] { try self.play(move, on: model) }
            try self.assertClocks(model, [310, 300])
            model.undo()
            XCTAssertEqual(model.record.moves.count, 2)
            XCTAssertTrue(model.clockRunning(.white))
            try self.assertClocks(model, [300, 300])
            model.undo()
            XCTAssertEqual(model.record.moves.count, 1)
            XCTAssertFalse(model.clockRunning(.black))
            model.redo()
            model.redo()
            try self.assertClocks(model, [310, 300])
            XCTAssertTrue(model.clockRunning(.black))
        }
    }

    @MainActor
    func testCheckmateAndResignationCanBeUndoneAndRedone() async throws {
        try await withSettings(TimeControl(minutes: 5, increment: 10)) {
            let model = self.game(human: .white, Replies())
            model.newLocalGame()
            for move in ["f2f3", "e7e5", "g2g4", "d8h4"] { try self.play(move, on: model) }
            XCTAssertEqual(model.result?.kind, "checkmate")
            model.undo()
            XCTAssertNil(model.result)
            XCTAssertEqual(model.record.moves.count, 3)
            model.redo()
            XCTAssertEqual(model.result?.kind, "checkmate")
            XCTAssertFalse(model.clockRunning(.white))
            model.undo()

            model.resign()
            XCTAssertFalse(model.canRedo, "Resigning starts a new ending")
            model.undo()
            XCTAssertNil(model.result)
            XCTAssertEqual(model.record.moves.count, 3, "Only the resignation is taken back")
            XCTAssertTrue(model.clockRunning(.black))
            model.redo()
            XCTAssertEqual(model.result?.kind, "resignation")
        }
    }

    @MainActor
    func testTimeoutResetRestoresHumanTurnAndRedoRestoresFlag() async throws {
        try await withSettings(TimeControl(minutes: 5, increment: 10)) {
            let replies = Replies()
            let model = self.game(human: .white, replies)
            for (move, reply) in [("e2e4", "e7e5"), ("g1f3", "b8c6"), ("f1b5", "a7a6")] {
                try self.play(move, on: model)
                try self.reply(reply, on: model, replies)
            }
            XCTAssertFalse(model.canUndoAndResetClock)
            model.undoAndResetClock()
            XCTAssertEqual(model.record.moves.count, 6)
            XCTAssertTrue(model.adjudicateExpiry(at: .distantFuture))
            AppSettings.shared.allowTakebacks = false
            XCTAssertFalse(model.canUndoAndResetClock)
            model.undoAndResetClock()
            XCTAssertEqual(model.flaggedColor, .white)
            AppSettings.shared.allowTakebacks = true
            model.reviewMove(1)
            XCTAssertFalse(model.canUndoAndResetClock)
            model.reviewMove(nil)
            // Changing the next game’s settings must not change this game or stack resets.
            model.preferredTimeControl = TimeControl(minutes: 15)
            for _ in 0..<2 {
                XCTAssertTrue(model.canUndoAndResetClock)
                model.undoAndResetClock()
                XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4", "e7e5", "g1f3", "b8c6"])
                XCTAssertNil(model.flaggedColor)
                XCTAssertNil(model.result)
                XCTAssertTrue(model.isHumanTurn)
                XCTAssertTrue(model.clockRunning(.white))
                XCTAssertFalse(model.canUndoAndResetClock)
                model.undoAndResetClock()
                try self.assertClocks(model, [300, 310])
                model.redo()
                XCTAssertEqual(model.record.moves.count, 6)
                XCTAssertEqual(model.flaggedColor, .white)
                XCTAssertEqual(model.timeLeft(.white), 0)
                XCTAssertEqual(model.result?.kind, "timeForfeit")
            }
            model.undo()
            try self.assertClocks(model, [310, 310])
        }
    }

    @MainActor
    func testTimeoutResetForBlackAndIneligibleFlags() async throws {
        try await withSettings(TimeControl(minutes: 10)) {
            let replies = Replies()
            let model = self.game(human: .black, replies)
            try self.reply("e2e4", on: model, replies)
            try self.play("e7e5", on: model)
            XCTAssertTrue(model.adjudicateExpiry(at: .distantFuture))
            XCTAssertEqual(model.flaggedColor, .white)
            XCTAssertFalse(model.canUndoAndResetClock)
            model.undo()
            try self.play("e7e5", on: model)
            try self.reply("g1f3", on: model, replies)
            XCTAssertTrue(model.adjudicateExpiry(at: .distantFuture))
            model.undoAndResetClock()
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4"])
            try self.assertClocks(model, [600, 600])
            try self.play("c7c5", on: model)
            XCTAssertFalse(model.canRedo)
            model.newLocalGame()
            try self.play("e2e4", on: model)
            try self.play("e7e5", on: model)
            XCTAssertTrue(model.adjudicateExpiry(at: .distantFuture))
            XCTAssertFalse(model.canUndoAndResetClock)
        }
    }

    @MainActor
    func testUndoAfterAFlagFallGivesThePlayerTheirTimeBackAndKeepsTheClockRunning() async throws {
        try await withSettings(TimeControl(minutes: 0.02)) {
            let model = self.game(human: .white, Replies())
            model.newLocalGame()
            for move in ["e2e4", "e7e5", "g1f3"] { try self.play(move, on: model) }
            @MainActor func flag() async throws {
                for _ in 0..<60 where model.result == nil { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertEqual(model.result?.kind, "timeForfeit")
            }
            try await flag()
            XCTAssertEqual(model.timeLeft(.black), 0)
            model.undo()
            XCTAssertNil(model.result)
            XCTAssertNil(model.flaggedColor)
            XCTAssertEqual(model.record.moves.count, 2)
            XCTAssertGreaterThan(try XCTUnwrap(model.timeLeft(.white)), 0.5)
            XCTAssertGreaterThan(try XCTUnwrap(model.timeLeft(.black)), 0.5)
            // The clock must tick again, so White can now lose on time.
            try await flag()
            XCTAssertEqual(model.flaggedColor, .white)
        }
    }

    @MainActor
    func testClockHistorySurvivesRelaunch() async throws {
        try await withSettings(TimeControl(minutes: 5, increment: 10)) {
            let name = "TakebackTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let model = GameModel(competitive: false, defaults: defaults)
            model.newLocalGame()
            for move in ["e2e4", "e7e5", "g1f3", "b8c6"] { try self.play(move, on: model) }
            let reopened = GameModel(competitive: false, defaults: defaults)
            try self.assertClocks(reopened, [310, 310])
            reopened.undo()
            try self.assertClocks(reopened, [310, 300])
            reopened.undo()
            try self.assertClocks(reopened, [300, 300])
        }
    }

    @MainActor
    func testCompetitiveGamesReviewAndTheSettingBlockUndoAndRedo() async throws {
        try await withSettings(nil) {
            let record = try PGNImporter.importGame("1. e4 e5 2. Nf3 Nc6 *").game
            let rated = GameModel(competitive: true, record: record)
            XCTAssertFalse(rated.canUndo)
            rated.undo()
            rated.redo()
            XCTAssertEqual(rated.record.moves.count, 4)
            rated.resign()
            XCTAssertFalse(rated.canUndo)

            let casual = GameModel(competitive: false, record: try PGNImporter.importGame("1. e4 e5 2. Nf3 Nc6 *").game)
            casual.undo()
            XCTAssertTrue(casual.canUndo && casual.canRedo)
            casual.reviewMove(1)
            XCTAssertFalse(casual.canUndo || casual.canRedo)
            casual.reviewMove(nil)
            AppSettings.shared.allowTakebacks = false
            XCTAssertFalse(casual.canUndo || casual.canRedo)
        }
    }

    @MainActor
    func testAppKitRevalidatesDisabledMoveItemsAgainstTheLiveGame() async throws {
        try await withSettings(nil) {
            _ = NSApplication.shared
            final class GameWindow: NSWindow {
                override var isKeyWindow: Bool { true }
            }
            let window = GameWindow(
                contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                styleMask: .titled, backing: .buffered, defer: true)
            let target = MoveMenuTarget()
            window.contentView = target
            let replies = Replies()
            let model = self.game(human: .black, replies)
            target.model = model
            let edit = NSMenu(title: "Edit")
            edit.autoenablesItems = false
            let undo = edit.addItem(withTitle: "Undo Move", action: nil, keyEquivalent: "z")
            let redo = edit.addItem(withTitle: "Redo Move", action: nil, keyEquivalent: "z")
            redo.keyEquivalentModifierMask = [.command, .shift]
            undo.isEnabled = false
            redo.isEnabled = false
            try self.reply("e2e4", on: model, replies)
            let before = model.position.fen
            try self.play("e7e5", on: model)
            try self.reply("g1f3", on: model, replies)
            let after = model.position.fen
            target.bind(edit)
            XCTAssertTrue(undo.isEnabled && !redo.isEnabled)
            XCTAssertEqual(undo.keyEquivalent, "z")
            XCTAssertEqual(undo.keyEquivalentModifierMask, [.command])
            let undoEvent = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero,
                    modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "z",
                    charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6))
            XCTAssertTrue(edit.performKeyEquivalent(with: undoEvent))
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4"])
            XCTAssertEqual(model.position.fen, before)
            XCTAssertTrue(model.isHumanTurn && model.canRedo)
            edit.autoenablesItems = true
            edit.update()
            XCTAssertTrue(!undo.isEnabled && redo.isEnabled)
            XCTAssertEqual(redo.keyEquivalent, "Z")
            XCTAssertEqual(redo.keyEquivalentModifierMask, [.command, .shift])
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero,
                    modifierFlags: [.command, .shift], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "z",
                    charactersIgnoringModifiers: "Z", isARepeat: false, keyCode: 6))
            XCTAssertTrue(edit.performKeyEquivalent(with: event))
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4", "e7e5", "g1f3"])
            XCTAssertEqual(model.position.fen, after)
            XCTAssertTrue(model.isHumanTurn && !model.canRedo)
            target.model = nil
            edit.update()
            XCTAssertFalse(undo.isEnabled || redo.isEnabled)
        }
    }

    @MainActor
    func testFocusedScenePublishesUndoAndRedoAfterAnEngineReply() async throws {
        try await withSettings(nil) {
            let replies = Replies()
            let model = self.game(human: .black, replies)
            let dialogs = GameDialogs()
            @MainActor func context() throws -> GameContext {
                try XCTUnwrap(dialogs.context(for: model, sheetOpen: false) { _ in })
            }
            try self.reply("e2e4", on: model, replies)
            let opening = try context()
            XCTAssertFalse(opening.canUndo || opening.canRedo)
            try self.play("e7e5", on: model)
            try self.reply("g1f3", on: model, replies)
            let answered = try context()
            XCTAssertTrue(answered.canUndo && !answered.canRedo)
            MoveHistoryCommand.undo.perform(on: answered.model, responder: nil)
            let undone = try context()
            XCTAssertTrue(!undone.canUndo && undone.canRedo)
            XCTAssertTrue(undone.model.isHumanTurn)
            MoveHistoryCommand.redo.perform(on: undone.model, responder: nil)
            let replayed = try context()
            XCTAssertTrue(replayed.canUndo && !replayed.canRedo)
            XCTAssertTrue(replayed.model.isHumanTurn)
            XCTAssertEqual(replayed.model.record.moves.map(\.uci), ["e2e4", "e7e5", "g1f3"])
            XCTAssertNil(dialogs.context(for: model, sheetOpen: true) { _ in })
        }
    }

    #if DEBUG
    @MainActor
    func testShortcutCaptureWaitsForDelayedDispatchAndRejectsMissingActions() async throws {
        try await withSettings(nil) {
            let model = GameModel(competitive: false, record: try PGNImporter.importGame("1. e4 e5 *").game)
            let dispatch = Task { @MainActor in
                try await Task.sleep(for: .milliseconds(150))
                MoveHistoryCommand.undo.perform(on: model, responder: nil)
            }
            let restored = try await waitForTakebackState { model.record.moves.isEmpty && model.canRedo }
            try await dispatch.value
            XCTAssertTrue(restored)
            let unexpectedRedo = try await waitForTakebackState(timeout: .milliseconds(40)) {
                model.record.moves.count == 2
            }
            XCTAssertFalse(unexpectedRedo)
        }
    }
    #endif

    @MainActor
    func testCommandZActsOnTextFirstThenMovesAndNeverOnAnnotations() async throws {
        try await withSettings(nil) {
            _ = NSApplication.shared
            let model = GameModel(competitive: false, record: try PGNImporter.importGame("1. e4 e5 *").game)
            model.toggleAnnotationSquare(28)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                styleMask: .titled, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
            editor.allowsUndo = true
            window.contentView?.addSubview(editor)
            window.makeFirstResponder(editor)
            XCTAssertFalse(TextEditing.shared.isActive)
            editor.insertText("note", replacementRange: NSRange(location: 0, length: 0))
            XCTAssertTrue(TextEditing.shared.isActive)
            MoveHistoryCommand.undo.perform(on: model, responder: editor)
            XCTAssertEqual(editor.string, "")
            MoveHistoryCommand.redo.perform(on: model, responder: editor)
            XCTAssertEqual(editor.string, "note")
            XCTAssertEqual(model.record.moves.count, 2)
            window.makeFirstResponder(nil)
            XCTAssertFalse(TextEditing.shared.isActive)

            MoveHistoryCommand.undo.perform(on: model, responder: window)
            XCTAssertTrue(model.record.moves.isEmpty)
            XCTAssertFalse(MoveHistoryCommand.undo.isAvailable(on: model))
            // Marks belong to their position and return with it.
            MoveHistoryCommand.redo.perform(on: model, responder: window)
            XCTAssertEqual(model.record.moves.count, 2)
            XCTAssertEqual(model.annotationSquares, [28])
            XCTAssertFalse(MoveHistoryCommand.redo.isAvailable(on: nil))
        }
    }
}
#endif
