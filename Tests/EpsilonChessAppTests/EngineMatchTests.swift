#if os(macOS)
@testable import ChessCore
import Foundation
import Darwin
import Observation
import XCTest
@testable import EpsilonChessApp

private final class RefusingMatchDefaults: UserDefaults, @unchecked Sendable {
    var refusedKey: String?
    override func set(_ value: Any?, forKey key: String) {
        if key != refusedKey { super.set(value, forKey: key) }
    }
}

final class EngineMatchTests: XCTestCase {
    func testUCISignedMateAndCentipawnPresentation() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for (fen, best, score, expected) in [
            ("7k/8/5KQ1/8/8/8/8/8 w - - 0 1", "g6g7", "mate 1", "mate in 1"),
            ("5rk1/6pp/7N/3Q4/8/8/8/6K1 b - - 0 1", "g8h8", "mate -2", "mated in 2"),
            (Position.startFEN, "e2e4", "cp -37", "-0.37"),
        ] {
            let position = try XCTUnwrap(Position(fen: fen))
            let script = """
                #!/bin/sh
                while read -r line; do
                  case "$line" in
                    uci) echo uciok ;;
                    "setoption name EpsilonEvaluator value Neural") echo info string EpsilonEvaluator Neural v1 ;;
                    isready) echo readyok ;;
                    go*) echo info depth 4 score \(score) pv \(best); echo bestmove \(best) ;;
                    quit) exit ;;
                  esac
                done
                """
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            for choice in [EngineChoice.external, .neural] {
                let engine = AppChessEngine(
                    limits: .fixed(depth: 4), choice: choice,
                    executablePath: file.path, multiPV: 1, fallbackOnExternalFailure: false)
                let decision = try XCTUnwrap(engine.decide(position))
                XCTAssertEqual(decision.evaluation, expected)
                XCTAssertEqual(decision.variations.first?.evaluation, expected)
            }
        }
    }

    func testBestMoveOwnsItsLineScoreAndNarration() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let other = "info multipv 1 score cp 999 pv d2d4 d7d5"
        let cases: [(String, String, String?)] = [
            (other, "", nil),
            ("info score cp 999", "", nil),
            ("info string score cp 999 pv e2e4", "", nil),
            ("info score cp 42 lowerbound pv e2e4", "e4", nil),
            ("info score cp -42 upperbound pv e2e4 e7e5", "e4 e5", nil),
            ("info score mate 3 lowerbound pv e2e4 c7c5", "e4 c5", nil),
            ("info score mate -3 upperbound pv e2e4", "e4", nil),
            ("info score cp 42 lowerbound pv e2e4\necho info score cp 61 pv e2e4 e7e5", "e4 e5", "0.61"),
            ("info score mate -3 upperbound pv e2e4\necho info score mate -2 pv e2e4", "e4", "mated in 2"),
            ("info score cp 61 pv e2e4\necho info score cp 42 lowerbound pv e2e4 c7c5", "e4 c5", nil),
            ("info score cp 42 pv e2e4 e7e5", "e4 e5", "0.42"),
            (other + "\necho info multipv 2 score cp -15 pv e2e4 c7c5", "e4 c5", "-0.15"),
            ("info pv e2e4 e7e5", "e4 e5", nil),
        ]
        for (info, line, score) in cases {
            let script = """
                #!/bin/sh
                while read -r line; do
                  case "$line" in
                    uci) echo uciok ;;
                    "setoption name EpsilonEvaluator value Neural") echo info string EpsilonEvaluator Neural v1 ;;
                    isready) echo readyok ;;
                    go*) echo \(info); echo bestmove e2e4 ;;
                    quit) exit ;;
                  esac
                done
                """
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            for choice in [EngineChoice.external, .neural] {
                let engine = AppChessEngine(
                    limits: .fixed(depth: 2), choice: choice,
                    executablePath: file.path, multiPV: 2, fallbackOnExternalFailure: false)
                let decision = try XCTUnwrap(engine.decide(.start))
                XCTAssertEqual(decision.san, "e4")
                XCTAssertEqual(decision.line, line, info)
                XCTAssertEqual(decision.evaluation, score, info)
                if line.isEmpty {
                    XCTAssertTrue(decision.variations.isEmpty)
                } else {
                    let chosen = try XCTUnwrap(decision.variations.first { $0.line == line })
                    XCTAssertEqual(chosen.evaluation, score, info)
                }
                let actor: MoveSpeaker = choice == .neural ? .epsilon(decision) : .external
                XCTAssertNil(CommentaryScript(before: .start, move: decision.move, speaker: actor, quality: nil))
                // Simulate a noteworthy classification to exercise the provider text boundary.
                let script = try XCTUnwrap(
                    CommentaryScript(
                        before: .start, move: decision.move, speaker: actor,
                        quality: MoveQuality(label: "Blunder", loss: 250)))
                for call in script.choices {
                    XCTAssertTrue(call.contains("e4"))
                    XCTAssertFalse(call.contains("d2") || call.contains("9.99") || call.contains("quiet move"))
                    XCTAssertFalse(call.contains("0.42") || call.contains("mate in 3") || call.contains("mated in 3"))
                }
            }
        }
    }

    func testNeuralRequiresConfirmationAndUsesNoProcedureNotes() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let engine = AppChessEngine(limits: .fixed(depth: 1), choice: .neural, executablePath: file.path, multiPV: 1)
        for confirmed in [false, true] {
            let script = """
                #!/bin/sh
                while read -r line; do
                  case "$line" in
                    uci) echo uciok ;;
                    "setoption name EpsilonEvaluator value Neural") \(confirmed ? "echo info string EpsilonEvaluator Neural v1" : ":") ;;
                    isready) echo readyok ;;
                    go*) echo bestmove e2e4 ;;
                    quit) exit ;;
                  esac
                done
                """
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            let decision = try XCTUnwrap(engine.decide(.start))
            if confirmed {
                XCTAssertEqual(decision.source, .neural)
                XCTAssertTrue(decision.notes.isEmpty)
                XCTAssertEqual(decision.move.uci, "e2e4")
            } else {
                XCTAssertNotEqual(decision.source, .neural)
                XCTAssertTrue(decision.summary.contains("fallback"))
            }
        }
    }

    func testCancellationBeforeProcessAttachmentTerminatesLateLaunch() throws {
        let token = EngineCancellationToken()
        token.cancel()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        let input = Pipe()
        process.standardInput = input
        let exited = expectation(description: "Late UCI process exits")
        process.terminationHandler = { _ in exited.fulfill() }
        try process.run()
        defer {
            token.detach(process)
            try? input.fileHandleForWriting.close()
        }
        token.attach(process)
        wait(for: [exited], timeout: 3)
    }

    @MainActor
    private func withMatch(
        pause: Bool = false, samePath: Bool = false, illegal: Bool = false, stubborn: Bool = false,
        priorGame: Bool = false,
        library: [ArchivedGame] = [], recoveryURL: URL? = nil, check: (GameModel, UserDefaults) async throws -> Void
    ) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Reports and lessons still use the app-wide store.
        let shared = UserDefaults.standard
        let keys = [SelfPlayLessons.key, "engineMatchReports.v1"]
        let saved = keys.map { shared.object(forKey: $0) }
        keys.forEach { shared.removeObject(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { shared.set(value, forKey: key) }
        }

        defaults.set(try JSONEncoder().encode(library), forKey: "archivedGames.v1")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let script = """
            #!/bin/sh
            if [ "\(stubborn ? "yes" : "no")" = yes ]; then
              trap '' TERM
              echo "$$" > "$0.pid"
              case "$0" in
                *.second) while read -r line; do :; done; exit ;;
              esac
            fi
            while read -r line; do
              case "$line" in
                uci) echo uciok ;;
                isready) echo readyok ;;
                position*g2g4) move=d8h4 ;;
                position*e7e5) move=g2g4 ;;
                position*f2f3) move=e7e5 ;;
                position*) move=\(illegal ? "e2e5" : "f2f3") ;;
                go*) echo "bestmove $move" ;;
                quit) [ -f "$0.pid" ] || exit ;;
              esac
            done
            """
        try script.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        var settings = EngineMatchSettings.defaults()
        if pause { settings.pauseAfterGame = true }
        settings.firstEngine = EngineMatchSide(choice: .external, executablePath: file.path)
        let second = file.appendingPathExtension("second")
        try FileManager.default.copyItem(at: file, to: second)
        defer { try? FileManager.default.removeItem(at: second) }
        settings.secondEngine = EngineMatchSide(choice: .external, executablePath: samePath ? file.path : second.path)
        defer {
            for path in [file, second] { try? FileManager.default.removeItem(at: path.appendingPathExtension("pid")) }
        }
        let model = GameModel(competitive: false, defaults: defaults, recoveryURL: recoveryURL)
        if priorGame {
            model.newLocalGame()
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "e2e4" }))
        }
        XCTAssertTrue(model.startEngineMatch(settings))
        defer { model.stopEngineMatch() }
        try await check(model, defaults)
    }

    @MainActor
    func testPauseBetweenGamesAllowsReviewAndAdvancesOnlyOnce() async throws {
        try await withMatch(pause: true) { model, defaults in
            let white = model.engineMatchWhiteName
            let black = model.engineMatchBlackName
            XCTAssertNotEqual(white, black)
            for _ in 0..<200 where !model.isBetweenMatchGames { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(model.isBetweenMatchGames)
            XCTAssertTrue(model.isEngineMatchRunning)
            XCTAssertEqual(model.engineMatchProgress, 1)
            XCTAssertEqual(model.matchMenuStatus, "Game 1 of 2 finished · Paused")
            XCTAssertTrue(model.position.isCheckmate)
            XCTAssertFalse(model.status.contains("thinking"))
            XCTAssertFalse(model.clockRunning(.white))
            XCTAssertFalse(model.clockRunning(.black))
            XCTAssertEqual(model.engineMatchWhiteName, white)
            XCTAssertEqual(model.engineMatchBlackName, black)
            XCTAssertEqual(model.archivedGames.count, 1)
            XCTAssertNil(model.latestEngineMatchReport)
            let saved = try XCTUnwrap(defaults.data(forKey: "engineMatchSettings.v1"))
            XCTAssertEqual(try JSONDecoder().decode(EngineMatchSettings.self, from: saved).pauseAfterGame, true)
            model.reviewMove(2)
            XCTAssertEqual(model.reviewPly, 2)
            XCTAssertFalse(model.position.isCheckmate)
            model.reviewMove(nil)
            XCTAssertTrue(model.position.isCheckmate)
            model.reviewMove(1)
            model.advanceEngineMatch()
            let nextID = model.gameID
            model.advanceEngineMatch()
            XCTAssertEqual(model.gameID, nextID)
            XCTAssertEqual(model.matchMenuStatus, "Playing game 2 of 2")
            XCTAssertFalse(model.isBetweenMatchGames)
            XCTAssertFalse(model.isReviewing)
            XCTAssertEqual(model.engineMatchWhiteName, black)
            XCTAssertEqual(model.engineMatchBlackName, white)
            for _ in 0..<200 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertFalse(model.isEngineMatchRunning)
            XCTAssertFalse(model.isBetweenMatchGames)
            let report = try XCTUnwrap(model.latestEngineMatchReport)
            XCTAssertEqual(report.games.map(\.gameNumber), [1, 2])
            XCTAssertEqual(Set(report.games.map(\.id)), Set(model.archivedGames.map(\.id)))
        }
    }

    @MainActor
    func testStopWhilePausedLeavesOneArchivedGame() async throws {
        try await withMatch(pause: true) { model, _ in
            for _ in 0..<200 where !model.isBetweenMatchGames { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(model.isBetweenMatchGames)
            model.reviewMove(1)
            model.stopEngineMatch()
            model.advanceEngineMatch()
            XCTAssertFalse(model.isEngineMatchRunning)
            XCTAssertFalse(model.isBetweenMatchGames)
            XCTAssertFalse(model.isReviewing)
            XCTAssertTrue(model.position.isCheckmate)
            XCTAssertEqual(model.archivedGames.count, 1)
            XCTAssertNil(model.latestEngineMatchReport)
        }
    }

    @MainActor
    func testSameExecutableCompletesWithoutLessons() async throws {
        try await withMatch(samePath: true) { model, _ in
            XCTAssertTrue(model.permitsCommentary)
            for _ in 0..<200 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            let report = try XCTUnwrap(model.latestEngineMatchReport)
            XCTAssertEqual(report.games.count, 2)
            XCTAssertEqual(Set(report.games.map(\.id)), Set(model.archivedGames.map(\.id)))
            XCTAssertNil(UserDefaults.standard.data(forKey: SelfPlayLessons.key))
        }
    }

    @MainActor
    private func useUntimedPreference() -> () -> Void {
        // The singleton reads defaults on first access. Snapshot both before
        // changing either, including the distinction between absent and empty.
        let settings = AppSettings.shared
        let code = settings.timeControlCode
        let stored = UserDefaults.standard.object(forKey: "timeControl")
        settings.timeControl = nil
        return {
            settings.timeControlCode = code
            UserDefaults.standard.set(stored, forKey: "timeControl")
        }
    }

    @MainActor
    func testClockReleasesClosedGameBetweenTicks() throws {
        let restore = useUntimedPreference()
        defer { restore() }
        AppSettings.shared.timeControlCode = "5+0"
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        weak var closed: GameModel?
        do {
            let model = GameModel(competitive: false, defaults: defaults)
            model.newLocalGame()
            XCTAssertNotNil(model.timeLeft(.white))
            closed = model
        }
        XCTAssertNil(closed, "A discarded clock must not keep saving into another game")
    }

    @MainActor
    func testUntimedPreferenceRestoresExistingClock() {
        let restoreOriginal = useUntimedPreference()
        defer { restoreOriginal() }
        AppSettings.shared.timeControlCode = "5+0"
        let restoreTimed = useUntimedPreference()
        XCTAssertNil(AppSettings.shared.timeControl)
        restoreTimed()
        XCTAssertEqual(AppSettings.shared.timeControlCode, "5+0")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "timeControl"), "5+0")
    }

    @MainActor
    func testSelfPlayLifecycleAndNativeRecheck() async throws {
        let defaults = UserDefaults.standard
        let keys = [SelfPlayLessons.key, "engineMatchSettings.v1", "engineMatchReports.v1"]
        let restoreClock = useUntimedPreference()
        let saved = keys.map { defaults.object(forKey: $0) }
        keys.forEach { defaults.removeObject(forKey: $0) }
        defer {
            restoreClock()
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }

        // Pick a real book candidate distinct from the fixed-depth search result.
        let limits = SearchLimits(maxDepth: 2, timeLimit: nil, mateSearchMoves: 1, useBook: true)
        var fixed = limits
        fixed.useBook = false
        let searched = try XCTUnwrap(ProcedureEngine(limits: fixed).decide(.start))
        let opening = searched.move.uci == "e2e4" ? "d2d4" : "e2e4"
        let cycle = ["g1f3", "g8f6", "f3g1", "f6g8"]
        // No player claims in autoplay. The fifth occurrence ends each game.
        let moves = [opening, "e7e5"] + Array(repeating: cycle, count: 4).flatMap { $0 }
        var replies: [GameModel.ReplyHandler] = []
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { replies.append($0) }
        defer { model.newLocalGame() }
        func playPair(_ settings: EngineMatchSettings, on target: GameModel) throws {
            XCTAssertTrue(target.startEngineMatch(settings))
            XCTAssertTrue(target.whiteAtBottom)
            target.flipped.toggle()
            for _ in 0..<2 {
                XCTAssertFalse(target.whiteAtBottom, "Keep the spectator orientation across games")
                for uci in moves {
                    let move = try XCTUnwrap(target.position.legalMoves().first { $0.uci == uci })
                    let reply = try XCTUnwrap(replies.popLast())
                    reply(
                        Decision(
                            move: move, san: target.position.san(move), source: .quiet,
                            summary: "", notes: [], line: "", evaluation: nil))
                }
            }
            XCTAssertFalse(target.isEngineMatchRunning)
            XCTAssertEqual(target.result?.kind, "fivefoldRepetition")
            XCTAssertEqual(target.latestEngineMatchReport?.games.count, 2)
        }

        XCTAssertTrue(model.startEngineMatch(.defaults()))
        let stale = try XCTUnwrap(replies.popLast())
        model.stopEngineMatch()
        stale(searched)
        XCTAssertTrue(model.lessons.games.isEmpty)
        var mixed = EngineMatchSettings.defaults()
        mixed.secondEngine = EngineMatchSide(choice: .external, executablePath: "/bin/cat")
        try playPair(mixed, on: model)
        XCTAssertTrue(model.lessons.games.isEmpty)
        let competitive = GameModel(competitive: true, record: GameRecord(), human: .white) { replies.append($0) }
        defer { competitive.newLocalGame() }
        try playPair(.defaults(), on: competitive)
        XCTAssertTrue(competitive.lessons.games.isEmpty)
        XCTAssertNil(defaults.data(forKey: SelfPlayLessons.key))
        XCTAssertTrue(model.lessons.games.isEmpty)
        try playPair(.defaults(), on: model)

        var restored = SelfPlayLessons.load()
        let report = try XCTUnwrap(model.latestEngineMatchReport)
        XCTAssertEqual(Set(restored.games.map(\.id)), Set(report.games.map(\.id)))
        restored.record(id: report.games[1].id, game: model.record)
        XCTAssertEqual(restored.games.count, 2)
        var game = GameRecord()
        let candidate = try XCTUnwrap(restored.reconsider(in: game))
        XCTAssertEqual(candidate.uci, opening)
        XCTAssertTrue(game.play(candidate))
        XCTAssertEqual(restored.reconsider(in: game)?.uci, "e7e5")
        let reply = try XCTUnwrap(restored.reconsider(in: game))
        XCTAssertTrue(game.play(reply))
        game.flagFell(.white)
        restored.record(id: "timeout", game: game)
        XCTAssertEqual(restored.games.count, 2)
        let book = Decision(
            move: candidate, san: Position.start.san(candidate), source: .book,
            summary: "", notes: [], line: "", evaluation: nil)
        var engine = AppChessEngine(limits: limits, choice: .epsilon, executablePath: "", multiPV: 1)
        XCTAssertEqual(engine.checked(book, in: .start)?.move, candidate)
        // Supply only the opening suggestion. Use the engine configured by the
        // new match, and let its normal completion handler commit the recheck.
        var firstTurn: (AppChessEngine, GameModel.ReplyHandler)?
        let next = GameModel(competitive: false, record: GameRecord(), human: .white) { selected, finish in
            if firstTurn == nil { firstTurn = (selected, finish) }
        }
        defer { next.newLocalGame() }
        XCTAssertTrue(next.startEngineMatch(.defaults()))
        let (selected, finish) = try XCTUnwrap(firstTurn)
        XCTAssertEqual(selected.reconsiderBookMove, candidate)
        let actual = try XCTUnwrap(selected.checked(book, in: .start))
        XCTAssertNotEqual(actual.source, .book)
        XCTAssertTrue(actual.summary.hasPrefix("Self-play:"))
        finish(actual)
        XCTAssertEqual(next.record.moves, [actual.move])
        XCTAssertEqual(next.lastDecision?.summary, actual.summary)
        next.newLocalGame()

        // At fixed depth the recheck also demonstrably changes the move.
        engine.reconsiderBookMove = selected.reconsiderBookMove
        let changed = try XCTUnwrap(engine.checked(book, in: .start))
        XCTAssertEqual(changed.move, searched.move)
        XCTAssertNotEqual(changed.move, candidate)
        XCTAssertTrue(Position.start.legalMoves().contains(changed.move))
        XCTAssertEqual(engine.checked(searched, in: .start)?.move, searched.move)
        model.enableLessons(false)
        try playPair(.defaults(), on: model)
        XCTAssertNil(SelfPlayLessons.load().reconsider(in: GameRecord()))
        XCTAssertEqual(SelfPlayLessons.load().games.count, 2)
        model.resetLessons()
        XCTAssertTrue(SelfPlayLessons.load().games.isEmpty)
    }

    @MainActor
    private func useNativeMatchPreferences() -> () -> Void {
        let defaults = UserDefaults.standard
        let keys = [
            "playingStyle", "soundsEnabled", "liveQuality", "learnOpeningMoves",
            "engineChoice", "useOpeningBook",
        ]
        let stored = keys.map { defaults.object(forKey: $0) }
        let settings = AppSettings.shared
        let savedSettings = (
            settings.playingStyle,
            settings.soundsEnabled,
            settings.liveQuality,
            settings.learnOpeningMoves,
            settings.engineChoice,
            settings.useOpeningBook
        )
        // Preserve production defaults while keeping real native self-play bounded in CI.
        settings.playingStyle = .beginnerFriendly
        settings.soundsEnabled = false
        settings.liveQuality = false
        settings.learnOpeningMoves = false
        settings.engineChoice = .epsilon
        settings.useOpeningBook = true

        return {
            settings.playingStyle = savedSettings.0
            settings.soundsEnabled = savedSettings.1
            settings.liveQuality = savedSettings.2
            settings.learnOpeningMoves = savedSettings.3
            settings.engineChoice = savedSettings.4
            settings.useOpeningBook = savedSettings.5
            // The setters write through, even for previously absent keys.
            for (key, value) in zip(keys, stored) {
                defaults.set(value, forKey: key)
            }
        }
    }

    @MainActor
    func testNativeMatchPreferencesRestoreMissingAndStoredValues() {
        let defaults = UserDefaults.standard
        let restoreOriginal = useNativeMatchPreferences()
        defer { restoreOriginal() }
        let existing: [String: NSObject] = [
            "playingStyle": NSNumber(value: EnginePlayingStyle.balanced.rawValue),
            "soundsEnabled": NSNumber(value: true),
            "liveQuality": NSNumber(value: true),
            "learnOpeningMoves": NSNumber(value: true),
            "engineChoice": EngineChoice.external.rawValue as NSString,
            "useOpeningBook": NSNumber(value: false),
        ]

        for key in existing.keys { defaults.removeObject(forKey: key) }
        let restoreMissing = useNativeMatchPreferences()
        restoreMissing()
        for key in existing.keys { XCTAssertNil(defaults.object(forKey: key), key) }

        for (key, value) in existing { defaults.set(value, forKey: key) }
        let restoreExisting = useNativeMatchPreferences()
        restoreExisting()
        for (key, value) in existing {
            XCTAssertEqual(defaults.object(forKey: key) as? NSObject, value, key)
        }
    }

    @MainActor
    func testRealEpsilonSelfPlayMatchCompletesPersistsAndRechecks() async throws {
        let defaults = UserDefaults.standard
        let keys = [
            SelfPlayLessons.key,
            "savedCurrentGame",
            "interruptedMatch.v1",
            "engineMatchSettings.v1",
            "engineMatchReports.v1",
            "archivedGames.v1", "archivedGames.v2",
            "boardAnnotations.v1",
        ]
        let restoreClock = useUntimedPreference()
        let savedDefaults = keys.map { defaults.object(forKey: $0) }
        keys.forEach { defaults.removeObject(forKey: $0) }

        let restorePreferences = useNativeMatchPreferences()
        defer {
            restorePreferences()
            restoreClock()
            for (key, value) in zip(keys, savedDefaults) {
                defaults.set(value, forKey: key)
            }
        }

        let matchSettings = EngineMatchSettings(
            firstEngine: EngineMatchSide(choice: .epsilon, executablePath: ""),
            secondEngine: EngineMatchSide(choice: .epsilon, executablePath: ""),
            games: 2,
            firstEngineStartsWhite: true,
            minutes: 1,
            increment: 0,
            useOpeningBook: true
        )

        func runNativeMatch(on model: GameModel) async throws -> EngineMatchReport {
            XCTAssertTrue(model.startEngineMatch(matchSettings))
            for _ in 0..<1800 where model.isEngineMatchRunning {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertFalse(model.isEngineMatchRunning, "Real native Epsilon self-play exceeded 90s timeout")
            XCTAssertNil(model.engineMatchError)
            let report = try XCTUnwrap(model.latestEngineMatchReport)
            XCTAssertEqual(report.games.count, 2)
            XCTAssertEqual(report.firstEngineWins + report.secondEngineWins + report.draws, 2)
            return report
        }

        func verifyLegalCompletedBoardGames(
            in report: EngineMatchReport, archived: [ArchivedGame], lessons: SelfPlayLessons
        ) throws {
            let archivedIDs = Set(archived.filter(\.isMatch).map(\.id))
            let lessonByID = Dictionary(uniqueKeysWithValues: lessons.games.map { ($0.id, $0) })
            for gameReport in report.games {
                XCTAssertEqual(gameReport.firstEngine, "Epsilon Engine")
                XCTAssertEqual(gameReport.secondEngine, "Epsilon Engine")
                XCTAssertTrue(["1-0", "0-1", "1/2-1/2"].contains(gameReport.resultCode))
                XCTAssertTrue(archivedIDs.contains(gameReport.id))

                let imported = try PGNImporter.importGame(gameReport.pgn)
                XCTAssertEqual(imported.headers["Event"], "Epsilon Chess Engine Match")
                XCTAssertEqual(imported.headers["White"], "Epsilon Engine")
                XCTAssertEqual(imported.headers["Black"], "Epsilon Engine")
                XCTAssertEqual(imported.resultToken, gameReport.resultCode)
                XCTAssertGreaterThanOrEqual(imported.game.moves.count, 2)
                XCTAssertNotNil(imported.game.result)
                XCTAssertNil(imported.game.adjudication)

                var replay = GameRecord(start: imported.game.start)
                for move in imported.game.moves {
                    let legal = try XCTUnwrap(replay.current.legalMoves().first { $0.uci == move.uci })
                    XCTAssertTrue(replay.play(legal))
                }
                XCTAssertEqual(replay.result, imported.game.result)

                let lesson = try XCTUnwrap(lessonByID[gameReport.id])
                XCTAssertEqual(lesson.white, imported.game.moves[0].uci)
                XCTAssertEqual(lesson.black, imported.game.moves[1].uci)
                XCTAssertEqual(lesson.winner, imported.game.result?.winner?.name)
            }
        }

        func firstFlaggedOpening(in lessons: SelfPlayLessons) -> (game: GameRecord, move: Move)? {
            let start = GameRecord()
            if let whiteFlagged = lessons.reconsider(in: start) {
                return (start, whiteFlagged)
            }
            for sample in lessons.games {
                var afterWhite = GameRecord()
                guard let white = afterWhite.current.legalMoves().first(where: { $0.uci == sample.white }),
                    afterWhite.play(white),
                    let blackFlagged = lessons.reconsider(in: afterWhite)
                else { continue }
                return (afterWhite, blackFlagged)
            }
            return nil
        }

        let model = GameModel(competitive: false)
        // Resetting to an untimed game also invalidates any resumed local clock.
        defer { model.newLocalGame() }
        let report = try await runNativeMatch(on: model)
        let persisted = SelfPlayLessons.load()
        XCTAssertTrue(persisted.enabled)
        XCTAssertEqual(persisted.games.count, 2)
        try verifyLegalCompletedBoardGames(in: report, archived: model.archivedGames, lessons: persisted)

        let relaunched = GameModel(competitive: false)
        defer { relaunched.newLocalGame() }
        XCTAssertEqual(relaunched.lessons.games.map(\.id), persisted.games.map(\.id))
        XCTAssertEqual(relaunched.latestEngineMatchReport?.id, report.id)
        XCTAssertEqual(
            Set(relaunched.archivedGames.filter(\.isMatch).map(\.id)),
            Set(report.games.map(\.id))
        )

        // Split wins can leave both balances at zero. The lifecycle test
        // independently guarantees a recheck using completed repetition draws.
        if let target = firstFlaggedOpening(in: relaunched.lessons) {
            let engine = AppChessEngine(
                limits: SearchLimits(maxDepth: 8, timeLimit: 1.0, useBook: true, playingStyle: .beginnerFriendly),
                choice: .epsilon,
                executablePath: "",
                multiPV: 1,
                fallbackOnExternalFailure: false,
                reconsiderBookMove: target.move
            )
            let flaggedBook = Decision(
                move: target.move,
                san: target.game.current.san(target.move),
                source: .book,
                summary: "",
                notes: [],
                line: "",
                evaluation: nil
            )
            let rechecked = try XCTUnwrap(engine.checked(flaggedBook, in: target.game.current))
            XCTAssertNotEqual(rechecked.source, .book)
            XCTAssertTrue(target.game.current.legalMoves().contains(rechecked.move))
            XCTAssertTrue(rechecked.summary.hasPrefix("Self-play: more losses and draws combined than wins with "))
            XCTAssertEqual(engine.checked(rechecked, in: target.game.current)?.move, rechecked.move)
        }

        relaunched.enableLessons(false)
        XCTAssertNil(firstFlaggedOpening(in: relaunched.lessons))
        XCTAssertEqual(SelfPlayLessons.load().games.count, persisted.games.count)
        relaunched.resetLessons()
        XCTAssertTrue(SelfPlayLessons.load().games.isEmpty)
        XCTAssertEqual(relaunched.latestEngineMatchReport?.id, report.id)
        XCTAssertEqual(
            Set(relaunched.archivedGames.filter(\.isMatch).map(\.id)),
            Set(report.games.map(\.id))
        )
    }

    @MainActor
    func testStubbornEngineExitsAfterMoveAndAfterStopDuringHandshake() async throws {
        try await withMatch(stubborn: true) { model, defaults in
            let settings = model.preferredEngineMatchSettings
            let second = settings.secondEngine.executablePath + ".pid"
            for _ in 0..<100 {
                if let value = try? String(contentsOfFile: second), !value.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            func pid(_ side: EngineMatchSide) throws -> pid_t {
                let text = try String(contentsOfFile: side.executablePath + ".pid")
                return try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            let firstPID = try pid(settings.firstEngine)
            let secondPID = try pid(settings.secondEngine)
            XCTAssertEqual(kill(firstPID, 0), -1)
            XCTAssertEqual(model.record.moves.map(\.uci), ["f2f3"])
            let restored = GameModel(competitive: false, defaults: defaults)
            XCTAssertTrue(restored.isLocalTwoPlayer)
            XCTAssertFalse(restored.isEngineMatchRunning)
            XCTAssertEqual(restored.record.moves.map(\.uci), ["f2f3"])
            model.stopEngineMatch()
            for _ in 0..<60 {
                if kill(secondPID, 0) == -1 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(kill(secondPID, 0), -1)
            XCTAssertNil(defaults.data(forKey: "interruptedMatch.v1"))
            restored.newLocalGame()
            model.newLocalGame()
        }
    }

    @MainActor
    func testImmediateRematchKeepsOnePlyInterruptedGameAcrossRelaunch() async throws {
        try await withMatch(stubborn: true) { match, liveDefaults in
            for _ in 0..<100 where match.record.moves.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(match.record.moves.map(\.uci), ["f2f3"])
            XCTAssertNil(liveDefaults.object(forKey: "savedCurrentGame"))
            let bytes = try XCTUnwrap(liveDefaults.data(forKey: "interruptedMatch.v1"))
            // Freeze the on-disk state at interruption, away from the live clock.
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(bytes, forKey: "interruptedMatch.v1")
            let restored = GameModel(competitive: false, defaults: defaults)
            XCTAssertTrue(restored.isCurrentGameSaved)
            XCTAssertEqual(restored.record.moves.map(\.uci), ["f2f3"])
            XCTAssertTrue(
                restored.permitsMatchStart {
                    XCTFail("The saved game should survive"); return false
                })
            XCTAssertTrue(restored.startEngineMatch(match.preferredEngineMatchSettings))
            XCTAssertEqual(defaults.data(forKey: "savedCurrentGame"), bytes)
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["f2f3"])
            restored.requestMatchStop { false }
            XCTAssertTrue(restored.isEngineMatchRunning)
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["f2f3"])
            restored.requestMatchStop { true }
            XCTAssertFalse(restored.isEngineMatchRunning)
            XCTAssertEqual(restored.record.moves.map(\.uci), ["f2f3"])
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["f2f3"])
        }
    }

    @MainActor
    func testRematchRefusesFailedCopyOrCleanupAndKeepsInterruptedGame() async throws {
        try await withMatch(stubborn: true) { match, liveDefaults in
            for _ in 0..<100 where match.record.moves.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            let bytes = try XCTUnwrap(liveDefaults.data(forKey: "interruptedMatch.v1"))
            for key in ["savedCurrentGame", "interruptedMatch.v1"] {
                let suite = UUID().uuidString
                let defaults = try XCTUnwrap(RefusingMatchDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                defaults.set(bytes, forKey: "interruptedMatch.v1")
                defaults.refusedKey = key
                let restored = GameModel(competitive: false, defaults: defaults)
                XCTAssertFalse(restored.startEngineMatch(match.preferredEngineMatchSettings))
                XCTAssertNotNil(restored.engineMatchError)
                XCTAssertFalse(
                    restored.startEngineMatch(match.preferredEngineMatchSettings), "Retry requires reopening")
                XCTAssertFalse(restored.isEngineMatchRunning)
                XCTAssertEqual(restored.record.moves.map(\.uci), ["f2f3"])
                XCTAssertEqual(defaults.data(forKey: "interruptedMatch.v1"), bytes)
                XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["f2f3"])
            }
        }
    }

    @MainActor
    func testFinishedMatchKeepsEpsilonPerspectiveUntilBoardReplacement() async throws {
        try await withMatch { original, defaults in
            var settings = original.preferredEngineMatchSettings
            original.stopEngineMatch()
            settings.secondEngine = EngineMatchSide(choice: .epsilon, executablePath: "")
            var replies: [GameModel.ReplyHandler] = []
            let model = GameModel(competitive: false, record: GameRecord(), human: .white, defaults: defaults) {
                _, reply in
                replies.append(reply)
            }
            XCTAssertTrue(model.startEngineMatch(settings))
            defer { model.stopEngineMatch() }
            for side in [PieceColor.black, .white] {
                XCTAssertEqual(model.reasoningSide, side)
                for uci in ["f2f3", "e7e5", "g2g4", "d8h4"] {
                    let reply = try XCTUnwrap(replies.popLast())
                    let move = try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci })
                    reply(
                        Decision(
                            move: move, san: model.position.san(move), source: .quiet,
                            summary: "", notes: [], line: "", evaluation: nil))
                }
            }
            XCTAssertFalse(model.isEngineMatchRunning)
            XCTAssertEqual(model.reasoningSide, .white)
            model.reviewMove(1)
            XCTAssertEqual(model.reviewPly, 1)
            XCTAssertEqual(GMPosition(model).perspective, .white)
            model.newGame(as: .white)
            XCTAssertEqual(model.reasoningSide, .black)
        }
    }

    @MainActor
    func testStopConfirmationDoesNotStopTheNextMatchGame() async throws {
        try await withMatch(priorGame: true) { original, defaults in
            original.stopEngineMatch()
            var replies: [GameModel.ReplyHandler] = []
            let model = GameModel(competitive: false, record: GameRecord(), human: .white, defaults: defaults) {
                _, reply in
                replies.append(reply)
            }
            XCTAssertTrue(model.startEngineMatch(.defaults()))
            defer { model.stopEngineMatch() }
            model.requestMatchStop {
                // Deliver checkmate while the modal event loop is still running.
                for uci in ["f2f3", "e7e5", "g2g4", "d8h4"] {
                    guard let reply = replies.popLast(),
                        let move = model.position.legalMoves().first(where: { $0.uci == uci })
                    else {
                        XCTFail("Missing scripted reply for \(uci)")
                        return false
                    }
                    reply(
                        Decision(
                            move: move, san: model.position.san(move), source: .quiet,
                            summary: "", notes: [], line: "", evaluation: nil))
                }
                return true
            }
            XCTAssertEqual(model.engineMatchProgress, 1)
            XCTAssertTrue(model.isEngineMatchRunning)
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["e2e4"])
        }
    }

    @MainActor
    func testStopMatchAsksBeforeDiscardingPositionAndResumesEarlierGame() async throws {
        try await withMatch(priorGame: true) { model, defaults in
            let saved = try XCTUnwrap(defaults.data(forKey: "savedCurrentGame"))
            model.requestMatchStop { false }
            XCTAssertTrue(model.isEngineMatchRunning)
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["e2e4"])
            model.requestMatchStop { true }
            XCTAssertFalse(model.isEngineMatchRunning)
            XCTAssertTrue(model.isLocalTwoPlayer)
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4"])
            XCTAssertEqual(defaults.data(forKey: "savedCurrentGame"), saved)
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["e2e4"])
        }
    }

    @MainActor
    func testNewGameAfterMatchAsksBeforeReplacingEarlierGame() async throws {
        try await withMatch(priorGame: true) { model, defaults in
            let saved = try XCTUnwrap(defaults.data(forKey: "savedCurrentGame"))
            for _ in 0..<200 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertNotNil(model.latestEngineMatchReport)
            XCTAssertNotNil(model.result)
            var prompts = 0
            NewGameChoice.local.start(on: model) {
                prompts += 1; return false
            }
            XCTAssertEqual(prompts, 1)
            XCTAssertNotNil(model.result)
            XCTAssertEqual(defaults.data(forKey: "savedCurrentGame"), saved)
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["e2e4"])
            NewGameChoice.local.start(on: model) {
                prompts += 1; return true
            }
            XCTAssertEqual(prompts, 2)
            XCTAssertTrue(model.isLocalTwoPlayer)
            XCTAssertTrue(model.record.moves.isEmpty)
            let reopened = GameModel(competitive: false, defaults: defaults)
            XCTAssertTrue(reopened.isLocalTwoPlayer)
            XCTAssertTrue(reopened.record.moves.isEmpty)
        }
    }

    @MainActor
    func testPriorLocalGameSurvivesMatchAndRelaunch() async throws {
        try await withMatch(priorGame: true) { model, defaults in
            let saved = try XCTUnwrap(defaults.data(forKey: "savedCurrentGame"))
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["e2e4"])
            for _ in 0..<200 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertNotNil(model.latestEngineMatchReport)
            XCTAssertEqual(defaults.data(forKey: "savedCurrentGame"), saved)
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["e2e4"])
        }
    }

    /// The first or the last game of the match cannot be saved. Saving it later
    /// must not archive it as an ordinary game or clear the earlier one.
    @MainActor
    func testSavingAMatchGameWithoutRecoveryFileKeepsPriorLocalGame() async throws {
        for failsAtStart in [true, false] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let path = folder.path
            @Sendable func setWritable(_ writable: Bool) {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: writable ? 0o700 : 0o500], ofItemAtPath: path)
            }
            defer {
                setWritable(true)
                try? FileManager.default.removeItem(at: folder)
            }
            if failsAtStart { setWritable(false) }
            let file = folder.appendingPathComponent("library-recovery.json")
            try await withMatch(priorGame: true, recoveryURL: file) { model, defaults in
                let saved = try XCTUnwrap(defaults.data(forKey: "savedCurrentGame"))
                if !failsAtStart {
                    // Runs as soon as the first match game is in the library.
                    withObservationTracking {
                        _ = model.archivedGames
                    } onChange: {
                        setWritable(false)
                    }
                }
                for _ in 0..<200 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
                XCTAssertFalse(model.isEngineMatchRunning)
                XCTAssertFalse(model.isCurrentGameSaved)
                XCTAssertEqual(model.archivedGames.count, failsAtStart ? 0 : 1)

                model.continueWithoutRecovery()
                XCTAssertTrue(model.isCurrentGameSaved)
                XCTAssertEqual(model.archivedGames.count, failsAtStart ? 1 : 2)
                XCTAssertTrue(model.archivedGames.allSatisfy { $0.isMatch && UUID(uuidString: $0.id) != nil })
                XCTAssertEqual(defaults.data(forKey: "savedCurrentGame"), saved)
                XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["e2e4"])
            }
        }
    }

    @MainActor
    func testStopRejectsStaleMoveAndKeepsLocalClockTicking() async throws {
        try await withMatch { model, _ in
            XCTAssertFalse(model.canImportGame)
            try model.importPGN(
                read: {
                    XCTFail("Read during match"); return "1. d4 *"
                },
                confirm: {
                    XCTFail("Prompt during match"); return true
                })
            XCTAssertTrue(model.isEngineMatchRunning)
            let move = try XCTUnwrap(model.position.legalMoves().first)
            model.play(move)
            XCTAssertTrue(model.record.moves.isEmpty)
            model.requestMatchStop {
                XCTFail("No earlier game"); return false
            }
            XCTAssertTrue(model.isLocalTwoPlayer)
            model.play(move)
            let reply = try XCTUnwrap(model.position.legalMoves().first)
            model.tap(reply.from)
            XCTAssertEqual(model.selected, reply.from)
            model.play(reply)
            let before = try XCTUnwrap(model.timeLeft(.white))
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertLessThan(try XCTUnwrap(model.timeLeft(.white)), before)
            XCTAssertEqual(model.record.moves.count, 2)
            model.newLocalGame()
        }
    }

    @MainActor
    func testEngineFailureDoesNotReplacePriorGame() async throws {
        try await withMatch(illegal: true, priorGame: true) { model, defaults in
            for _ in 0..<100 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertFalse(model.isEngineMatchRunning)
            XCTAssertTrue(model.isLocalTwoPlayer)
            XCTAssertEqual(model.record.moves.map(\.uci), ["e2e4"])
            XCTAssertEqual(GameModel(competitive: false, defaults: defaults).record.moves.map(\.uci), ["e2e4"])
        }
    }

    @MainActor
    func testIllegalBestMoveStopsWithoutFallback() async throws {
        try await withMatch(illegal: true) { model, _ in
            for _ in 0..<100 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertFalse(model.isEngineMatchRunning)
            XCTAssertNotNil(model.engineMatchError)
            XCTAssertTrue(model.record.moves.isEmpty)
            XCTAssertTrue(model.engineMatchReports.isEmpty)
            model.newLocalGame()
        }
    }

    @MainActor
    func testPairedCheckmatesArchiveOncePerGame() async throws {
        let ordinary = (0..<201).map {
            ArchivedGame(id: "ordinary-\($0)", playedAt: .distantPast, result: "draw", timeControl: nil, pgn: "")
        }
        let matchesBefore = (0..<201).map {
            ArchivedGame(
                id: "engine-\($0)", playedAt: .distantPast, result: "draw", timeControl: nil,
                pgn: "", engineMatch: true)
        }
        let library = ordinary + matchesBefore
        try await withMatch(library: library) { model, defaults in
            for _ in 0..<200 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            let report = try XCTUnwrap(model.latestEngineMatchReport)
            XCTAssertEqual(report.games.map { $0.resultCode }, ["0-1", "0-1"])
            XCTAssertEqual(report.firstEngineWins, 1)
            XCTAssertEqual(report.secondEngineWins, 1)
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertFalse(model.isEngineMatchRunning)
            let final = try PGNImporter.importGame(model.annotatedPGN)
            XCTAssertEqual(final.headers["Event"], "Epsilon Chess Engine Match")
            XCTAssertEqual(final.headers["White"], report.settings.secondEngine.name)
            XCTAssertEqual(final.headers["Black"], report.settings.firstEngine.name)
            XCTAssertNotEqual(final.headers["White"], final.headers["Black"])

            let ids = model.archivedGames.map(\.id)
            XCTAssertEqual(Set(ids).count, 404)
            XCTAssertTrue(Set(library.map(\.id)).isSubset(of: Set(ids)))
            let reopened = GameModel(competitive: false, defaults: defaults)
            XCTAssertEqual(Set(reopened.archivedGames.map(\.id)), Set(ids))
            XCTAssertEqual(reopened.archivedGames.filter(\.isMatch).count, 203)
            let newIDs = Set(report.games.map(\.id))
            let matches = reopened.archivedGames.filter { newIDs.contains($0.id) }
            XCTAssertEqual(matches.count, 2)
            XCTAssertTrue(matches.allSatisfy(\.isMatch))
            let stored = defaults.data(forKey: "archivedGames.v2")
            model.newLocalGame()
            XCTAssertEqual(try PGNImporter.importGame(model.annotatedPGN).headers["White"], "White")
            for entry in matches {
                reopened.loadArchivedGame(entry)
                XCTAssertEqual(reopened.result?.kind, "checkmate")
                let original = try PGNImporter.importGame(entry.pgn)
                XCTAssertEqual(
                    try PGNImporter.importGame(reopened.annotatedPGN).headers["White"], original.headers["White"])
                XCTAssertEqual(Set(reopened.archivedGames.map(\.id)), Set(ids))
                XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), stored)
            }
        }
    }

    @MainActor
    func testMatchKeepsFinishedGameThatCouldNotBeSaved() async throws {
        try await withMatch { model, defaults in
            // Another writer changes storage, which pauses saving during game one.
            defaults.set(Data("{".utf8), forKey: "savedCurrentGame")
            for _ in 0..<200 where model.isEngineMatchRunning { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertFalse(model.isEngineMatchRunning)
            XCTAssertNil(model.latestEngineMatchReport)
            XCTAssertTrue(model.archivedGames.isEmpty)
            XCTAssertFalse(model.isCurrentGameSaved)
            XCTAssertNotNil(model.engineMatchError)
            XCTAssertEqual(model.record.moves.map(\.uci), ["f2f3", "e7e5", "g2g4", "d8h4"])
            XCTAssertEqual(
                try PGNImporter.importGame(model.annotatedPGN).headers["Event"], "Epsilon Chess Engine Match")
            var asked = false
            XCTAssertFalse(
                model.permitsReplacement {
                    asked = true; return false
                })
            XCTAssertTrue(asked)
        }
    }

    @MainActor
    func testLegacyMatchTimeoutIsTerminalWhenReopened() async throws {
        try await withMatch { model, _ in
            var game = GameRecord()
            game.flagFell(.white)
            let entry = ArchivedGame(
                id: UUID().uuidString, playedAt: Date(), result: "Timeout",
                timeControl: nil, pgn: game.exportPGN())
            model.loadArchivedGame(entry)
            XCTAssertEqual(model.result, game.result)
            XCTAssertFalse(model.isHumanTurn)
            XCTAssertTrue(model.archivedGames.isEmpty)
        }
    }
}
#endif
