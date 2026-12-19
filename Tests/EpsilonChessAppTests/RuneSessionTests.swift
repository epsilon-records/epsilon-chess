#if os(macOS)
import ChessCore
import XCTest
import Darwin
@testable import EpsilonChessApp

final class RuneSessionTests: XCTestCase {
    @MainActor
    func testGameColumnsFillWindowAndKeepSquareBoard() async {
        for size in [CGSize(width: 880, height: 520), CGSize(width: 960, height: 560),
                     CGSize(width: 1240, height: 700), CGSize(width: 1800, height: 875)] {
            let layout = GameColumns(size: size)
            XCTAssertEqual(layout.history + layout.board + layout.reasoning, size.width)
            XCTAssertGreaterThanOrEqual(layout.history, 240)
            XCTAssertGreaterThanOrEqual(layout.reasoning, 260)
            XCTAssertEqual(layout.board, min(size.width - 510, size.height - BoardView.toolbarHeight))
            XCTAssertEqual(layout.openingBelowBoard, size.height - layout.board - BoardView.toolbarHeight >= 36)
        }
    }

    @MainActor
    func testDefaultAndSavedInterfaceUseOneHost() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        typealias Interface = DesktopLauncher.Interface
        let args = ["EpsilonChess"]
        XCTAssertEqual(Interface(arguments: args, defaults: defaults), .swiftUI)
        defaults.set("unknown", forKey: Interface.preferenceKey)
        XCTAssertEqual(Interface(arguments: args, defaults: defaults), .swiftUI)
        defaults.set(Interface.rune.rawValue, forKey: Interface.preferenceKey)
        XCTAssertEqual(Interface(arguments: args + ["--swiftui"], defaults: defaults), .swiftUI)
        XCTAssertEqual(Interface(arguments: args, defaults: defaults), .rune)
        defaults.set(Interface.swiftUI.rawValue, forKey: Interface.preferenceKey)
        XCTAssertEqual(Interface(arguments: args, defaults: defaults), .swiftUI)
        let app = URL(fileURLWithPath: "/Moved app/Epsilon Chess.app")
        XCTAssertEqual(RuneDesktop.libraryURL(bundle: app).path,
                       "/Moved app/Epsilon Chess.app/Contents/Frameworks/libepsilon_desktop.dylib")
        let dev = RuneDesktop.libraryURL(bundle: URL(fileURLWithPath: "/tmp/debug"),
                                        source: "/repo/Sources/EpsilonChessApp/RuneDesktop.swift")
        XCTAssertEqual(dev.path, "/repo/desktop/target/release/libepsilon_desktop.dylib")
    }

    @MainActor
    func testArrowGestureTogglesOnlyTheReviewedPosition() async throws {
        let defaults = UserDefaults.standard
        let key = "boardAnnotations.v1"
        let original = defaults.data(forKey: key)
        defer { defaults.set(original, forKey: key) }
        let record = try PGNImporter.importGame("1. e4 e5 *").game
        let session = RuneSession(GameModel(competitive: false, record: record))
        session.dispatch("Back")
        session.dispatch("arrow g1f3")
        let snapshot = try XCTUnwrap(JSONSerialization.jsonObject(with: session.snapshot()) as? [String: Any])
        XCTAssertEqual(snapshot["arrows"] as? [[Int]], [[6, 21]])
        XCTAssertTrue(session.game.annotatedPGN.contains("[%cal Gg1f3]"))
        XCTAssertEqual(session.game.record.sanMoves, ["e4", "e5"])
        session.dispatch("Live")
        XCTAssertTrue(session.game.annotationArrows.isEmpty)
        session.dispatch("Back")
        session.dispatch("arrow g1f3")
        XCTAssertTrue(session.game.annotationArrows.isEmpty)
    }

    @MainActor
    func testMarksWaitForPromotionAndMoveConfirmation() async throws {
        let settings = AppSettings.shared
        let saved = (settings.autoQueen, settings.confirmMove)
        let defaults = UserDefaults.standard
        let keys = ["boardAnnotations.v1", "autoQueen", "confirmMove"]
        let original = keys.map { defaults.object(forKey: $0) }
        defer {
            (settings.autoQueen, settings.confirmMove) = saved
            for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
        }
        settings.autoQueen = false
        settings.confirmMove = true
        let start = try XCTUnwrap(Position(fen: "4k3/P7/8/8/8/8/8/4K3 w - - 0 1"))
        let game = GameModel(competitive: true, record: GameRecord(start: start))
        let session = RuneSession(game)
        let e4 = try XCTUnwrap(Sq.parse("e4"))
        session.dispatch("mark e4")
        XCTAssertEqual(game.annotationSquares, [e4])
        let persisted = try XCTUnwrap(defaults.data(forKey: "boardAnnotations.v1"))

        session.dispatch("drop a7a8")
        let picker = try XCTUnwrap(game.promotionChoices)
        session.dispatch("mark e4")
        XCTAssertEqual(game.promotionChoices?.id, picker.id)
        XCTAssertEqual(game.annotationSquares, [e4])
        XCTAssertEqual(defaults.data(forKey: "boardAnnotations.v1"), persisted)

        session.dispatch("knight")
        session.dispatch("mark d4")
        XCTAssertEqual(game.pendingMove?.uci, "a7a8n")
        XCTAssertEqual(game.annotationSquares, [e4])
        XCTAssertEqual(defaults.data(forKey: "boardAnnotations.v1"), persisted)

        session.dispatch("Cancel")
        session.dispatch("mark e4")
        XCTAssertTrue(game.annotationSquares.isEmpty)
        XCTAssertTrue(game.record.moves.isEmpty)
    }

    @MainActor
    func testExclusiveWriterReleasesWithoutUnlinking() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let first = try DesktopSession.acquire(at: path)
        XCTAssertThrowsError(try DesktopSession.acquire(at: path)) { error in
            XCTAssertEqual((error as? POSIXError)?.code, .EAGAIN)
        }
        XCTAssertEqual(close(first), 0)
        let second = try DesktopSession.acquire(at: path)
        XCTAssertEqual(close(second), 0)
    }

    @MainActor
    func testLocalCaptionsRespectPracticeRestrictions() async throws {
        let defaults = UserDefaults.standard
        let key = "automaticCommentary"
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        defaults.set(true, forKey: key)
        let forbidden = RuneSession(GameModel(competitive: true, record: GameRecord()))
        forbidden.dispatch("Speak")
        forbidden.dispatch("Captions")
        let hidden = try snapshot(forbidden)
        XCTAssertFalse(forbidden.game.commentary.enabled)
        XCTAssertEqual(hidden["analysis"] as? String, "")
        XCTAssertEqual(hidden["position_context"] as? String, "")
        XCTAssertEqual(hidden["voice_mode"] as? String, "")
        XCTAssertEqual(hidden["voice_allowed"] as? Bool, false)

        let game = GameModel(competitive: false, record: GameRecord(), human: .white, requestReply: { _ in })
        let session = RuneSession(game)
        XCTAssertEqual(try snapshot(session)["commentary"] as? Bool, true)
        XCTAssertEqual(try snapshot(session)["voice_mode"] as? String, "Offline voice")
        game.play(try XCTUnwrap(game.position.legalMoves().first { $0.uci == "e2e4" }))
        let state = try snapshot(session)
        XCTAssertTrue((state["caption"] as? String)?.contains("e2 to e4") == true)
        session.dispatch("Silence")
        XCTAssertEqual(try snapshot(session)["commentary"] as? Bool, false)
        XCTAssertTrue(game.commentary.caption.isEmpty)
        XCTAssertEqual(try snapshot(session)["voice_mode"] as? String, "Commentary off")
        session.dispatch("Captions")
        XCTAssertEqual(try snapshot(session)["voice_mode"] as? String, "Captions only")
        defaults.set(false, forKey: key)
        XCTAssertEqual(try snapshot(session)["commentary"] as? Bool, false)
        game.loadImportedGame(try PGNImporter.importGame("1. e4 e5 *"))
        XCTAssertEqual(try snapshot(session)["commentary"] as? Bool, false)
    }

    @MainActor
    private func snapshot(_ session: RuneSession) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: session.snapshot()) as? [String: Any])
    }

    @MainActor
    func testRuneCaptureHistoryAndSharedLegend() async throws {
        let game = try PGNImporter.importGame("1. e4 e5 2. Nf3 Nc6 3. Nxe5 Nxe5 *").game
        let session = RuneSession(GameModel(competitive: false, record: game))
        let live = try snapshot(session)
        XCTAssertEqual(live["captures"] as? [[String]], [["Black pawn"], ["White knight"]])
        let legend = try XCTUnwrap(live["legend"] as? [[String]])
        XCTAssertEqual(legend.map { $0[1] }, MoveLegend.entries.map { $0.label })
        XCTAssertEqual(legend.map { $0[0] }, MoveLegend.entries.map { MoveQuality.symbol(for: $0.label) })
        session.dispatch("Back")
        XCTAssertEqual(try snapshot(session)["captures"] as? [[String]], [["Black pawn"], []])
        session.dispatch("First")
        XCTAssertEqual(try snapshot(session)["captures"] as? [[String]], [[], []])
        session.dispatch("Live")
        XCTAssertEqual(try snapshot(session)["caption"] as? String, "")
    }

    @MainActor
    func testRuneDecisionIsIndependentOfCaptionAndHiddenDuringReview() async throws {
        let settings = AppSettings.shared
        let saved = (settings.showExplanations, settings.learnOpeningMoves, settings.engineChoice)
        defer { (settings.showExplanations, settings.learnOpeningMoves, settings.engineChoice) = saved }
        settings.showExplanations = true
        settings.learnOpeningMoves = false
        settings.engineChoice = .epsilon
        let decision = try XCTUnwrap(ProcedureEngine(limits: .fixed(depth: 2)).decide(.start))
        var reply: GameModel.ReplyHandler?
        let game = GameModel(competitive: false, record: GameRecord(), human: .black) { reply = $0 }
        let session = RuneSession(game)
        session.dispatch("Captions")
        reply?(decision)
        let state = try snapshot(session)
        let analysis = try XCTUnwrap(state["analysis"] as? String)
        XCTAssertTrue(analysis.contains(decision.summary))
        XCTAssertTrue(analysis.contains(try XCTUnwrap(game.lastChoice?.explanation)))
        XCTAssertFalse(try XCTUnwrap(state["caption"] as? String).isEmpty)
        let recordedAfter = try XCTUnwrap(game.lastChoice?.after)
        XCTAssertEqual(state["position_context"] as? String, recordedAfter)
        // The next human move changes the board while the previous choice remains.
        game.play(try XCTUnwrap(game.position.legalMoves().first { $0.uci == "e7e5" }))
        let next = try snapshot(session)
        XCTAssertEqual(next["position_context"] as? String, try XCTUnwrap(game.position.positionExplanation))
        XCTAssertEqual(next["analysis"] as? String, analysis)
        XCTAssertTrue(analysis.contains("After \(decision.san) · " + recordedAfter))
        reply?(nil)
        session.dispatch("Back")
        let reviewed = try snapshot(session)
        XCTAssertFalse(try XCTUnwrap(reviewed["analysis"] as? String).contains("Engine reasoning"))
        XCTAssertEqual(reviewed["caption"] as? String, "")
        XCTAssertEqual(reviewed["position_context"] as? String, recordedAfter)
        session.dispatch("Live")
        settings.showExplanations = false
        XCTAssertEqual(try snapshot(session)["analysis"] as? String, "")
        XCTAssertEqual(try snapshot(session)["position_context"] as? String, "")
    }

    @MainActor
    func testRuneTimeoutKeepsTerminalReactionsVisibleAndStopsMusic() async throws {
        let audio = GameAudio.shared
        let saved = (audio.gameVisible, audio.musicActive)
        defer { (audio.gameVisible, audio.musicActive) = saved }
        var game = GameRecord()
        game.flagFell(.white)
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        model.loadImportedGame(try PGNImporter.importGame(game.exportPGN()))
        let state = try snapshot(RuneSession(model))
        XCTAssertEqual(state["status"] as? String, "Black wins on time. White’s clock expired.")
        XCTAssertTrue(audio.gameVisible)
        XCTAssertFalse(audio.musicActive)

        let start = try XCTUnwrap(Position(fen: "4k3/8/8/8/8/8/8/R3K3 w - - 0 50"))
        var draw = GameRecord(start: start)
        draw.flagFell(.white)
        model.loadImportedGame(try PGNImporter.importGame(draw.exportPGN()))
        let drawn = try snapshot(RuneSession(model))
        XCTAssertEqual(drawn["status"] as? String, "Draw on time. White’s clock expired, but Black cannot checkmate.")
    }

    @MainActor
    func testReviewBadgeAndPlaybackFollowVisiblePly() async throws {
        let settings = AppSettings.shared
        let live = settings.liveQuality
        defer { settings.liveQuality = live }
        settings.liveQuality = true
        let record = try PGNImporter.importGame("1. e4 e5 *").game
        let session = RuneSession(GameModel(competitive: false, record: record))
        let audio = GameAudio.shared
        let playing = audio.gameVisible
        defer { audio.gameVisible = playing }
        _ = try session.snapshot()
        XCTAssertTrue(audio.gameVisible)
        session.dispatch("Back")
        let deadline = ContinuousClock.now + .seconds(5)
        while session.game.displayedQuality == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: session.snapshot()) as? [String: Any])
        XCTAssertEqual(state["badge"] as? String, session.game.displayedQuality?.symbol)
        XCTAssertTrue((state["explanation"] as? String)?.contains("Book") == true)
        XCTAssertEqual((state["last"] as? [Int])?.last, Sq.parse("e4"))
        XCTAssertFalse(audio.gameVisible)
        settings.liveQuality = false
        let hidden = try XCTUnwrap(JSONSerialization.jsonObject(with: session.snapshot()) as? [String: Any])
        XCTAssertEqual(hidden["badge"] as? String, "")
    }

    @MainActor
    func testBoardPremoveReplayAndPGN() async throws {
        let settings = AppSettings.shared
        let saved = (settings.enablePremoves, settings.confirmMove, settings.soundsEnabled, settings.learnOpeningMoves)
        defer { (settings.enablePremoves, settings.confirmMove, settings.soundsEnabled, settings.learnOpeningMoves) = saved }
        settings.enablePremoves = true
        settings.confirmMove = false
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false
        var replies: [GameModel.ReplyHandler] = []
        let game = GameModel(competitive: true, record: GameRecord(), human: .black) {
            replies.append($0)
        }
        let session = RuneSession(game)
        session.dispatch("e7")
        session.dispatch("e5")
        XCTAssertEqual(game.premove?.uci, "e7e5")
        let reply = try XCTUnwrap(replies.first)
        let move = try XCTUnwrap(game.position.legalMoves().first { $0.uci == "e2e4" })
        reply(Decision(move: move, san: "e4", source: .quiet, summary: "", notes: [], line: "", evaluation: nil))
        XCTAssertEqual(game.record.sanMoves, ["e4", "e5"])
        let imported = try PGNImporter.importGame(game.annotatedPGN)
        XCTAssertEqual(imported.game.sanMoves, ["e4", "e5"])
        try checkReplay(imported.game)
    }

    @MainActor
    private func checkReplay(_ record: GameRecord) throws {
        let game = GameModel(competitive: false, record: record)
        let session = RuneSession(game)
        session.dispatch("First")
        XCTAssertEqual(game.position.fen, Position.startFEN)
        session.dispatch("Next")
        XCTAssertEqual(game.reviewPly, 1)
        session.dispatch("Live")
        XCTAssertNil(game.reviewPly)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: session.snapshot()) as? [String: Any])
        let pieces = try XCTUnwrap(json["pieces"] as? [String])
        XCTAssertEqual(pieces.count, 64)
        XCTAssertEqual(pieces[Sq.parse("e5")!], "Black pawn")
    }

    @MainActor
    func testFallbackToRuneAndBackThroughSharedStorage() async throws {
        let defaults = UserDefaults.standard
        let keys = ["savedCurrentGame", "interruptedMatch.v1", "archivedGames.v1"]
        let original = keys.map { defaults.object(forKey: $0) }
        let settings = AppSettings.shared
        let saved = (settings.confirmMove, settings.timeControlCode, settings.soundsEnabled, settings.learnOpeningMoves)
        defer {
            for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
            (settings.confirmMove, settings.timeControlCode, settings.soundsEnabled, settings.learnOpeningMoves) = saved
        }
        for key in keys { defaults.removeObject(forKey: key) }
        settings.confirmMove = false
        settings.timeControl = nil
        settings.soundsEnabled = false
        settings.learnOpeningMoves = false

        let fallback = GameModel(competitive: false)
        fallback.newLocalGame()
        fallback.tap(try XCTUnwrap(Sq.parse("e2")))
        fallback.tap(try XCTUnwrap(Sq.parse("e4")))

        let rune = RuneSession(GameModel(competitive: false))
        XCTAssertEqual(rune.game.position.fen, fallback.position.fen)
        XCTAssertTrue(rune.game.isLocalTwoPlayer)
        rune.dispatch("drop e7e4")
        XCTAssertEqual(rune.game.record.sanMoves, ["e4"])
        rune.dispatch("drop e7e5")
        XCTAssertEqual(rune.game.record.sanMoves, ["e4", "e5"])
        let active = try XCTUnwrap(defaults.data(forKey: "savedCurrentGame"))
        rune.importText("1. e5 *", fen: false)
        rune.importText("bad FEN", fen: true)
        XCTAssertEqual(defaults.data(forKey: "savedCurrentGame"), active)
        let resumed = GameModel(competitive: false)
        XCTAssertEqual(resumed.position.fen, rune.game.position.fen)
        XCTAssertEqual(resumed.record.sanMoves, ["e4", "e5"])
        XCTAssertTrue(resumed.isLocalTwoPlayer)
        XCTAssertEqual(defaults.object(forKey: "archivedGames.v1") as? Data, nil)
    }

    @MainActor
    func testRejectIllegalAndConfirmLegal() async throws {
        let settings = AppSettings.shared
        let saved = settings.confirmMove
        defer { settings.confirmMove = saved }
        settings.confirmMove = true
        let game = GameModel(competitive: true, record: GameRecord())
        let session = RuneSession(game)
        session.dispatch("e2")
        XCTAssertEqual(game.legalTargets, Set([Sq.parse("e3")!, Sq.parse("e4")!]))
        session.dispatch("e5")
        XCTAssertNil(game.pendingMove)
        session.dispatch("Cancel")
        session.dispatch("e2")
        session.dispatch("e4")
        XCTAssertEqual(game.pendingMove?.uci, "e2e4")
        session.dispatch("Cancel")
        XCTAssertNil(game.pendingMove)
        XCTAssertTrue(game.record.moves.isEmpty)
    }
}
#endif
