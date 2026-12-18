#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class GameCommandTests: XCTestCase {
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
}
#endif
