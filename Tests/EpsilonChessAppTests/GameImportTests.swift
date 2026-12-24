#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class GameImportTests: XCTestCase {
    @MainActor
    func testContradictoryAdjudicationsLeaveGameAndLibraryIntact() async throws {
        let defaults = UserDefaults.standard
        let keys = ["archivedGames.v1", "savedCurrentGame", "interruptedMatch.v1", "archivedGames.v2"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        let cases = [
            ("k7/8/8/8/8/8/8/4K2R w - - 0 1", "resignation", "0-1"),
            ("k1n5/2K5/8/3N4/8/8/8/8 b - - 0 1", "timeoutWithInsufficientMaterial", "1/2-1/2"),
        ]
        var entries = [ArchivedGame]()
        for (fen, kind, score) in cases {
            let plain = "[FEN \"\(fen)\"]\n[Result \"\(score)\"]\n\n{original} \(score)"
            let recorded = try PGNImporter.importGame(plain)
            XCTAssertEqual(recorded.game.result?.kind, "recorded")
            XCTAssertEqual(recorded.resultToken, score)
            for tag in ["", "[EpsilonAdjudication \"\(kind)\"]\n"] {
                entries.append(
                    ArchivedGame(
                        id: "\(entries.count)|\(kind)", playedAt: Date(),
                        result: score, timeControl: nil, pgn: tag + plain))
            }
        }
        // Even when the score agrees, the PGN and library cannot silently swap reasons.
        entries.append(
            ArchivedGame(
                id: Position.startFEN + "|e2e4|resignation|Black", playedAt: Date(),
                result: "White resigns. Black wins.",
                timeControl: nil, pgn: "[EpsilonAdjudication \"timeForfeit\"]\n1.e4 0-1"))
        let bytes = try JSONEncoder().encode(entries)
        defaults.set(bytes, forKey: keys[0])
        let model = GameModel(competitive: false)
        try model.importPGN(read: { "1.d4 d5 *" }, confirm: { true })
        let snapshot = try XCTUnwrap(defaults.data(forKey: keys[1]))
        for entry in entries {
            model.loadArchivedGame(entry)
            XCTAssertTrue(model.storageError?.contains("adjudication") == true)
            XCTAssertEqual(model.record.sanMoves, ["d4", "d5"])
            XCTAssertEqual(defaults.data(forKey: keys[0]), bytes)
            XCTAssertEqual(defaults.data(forKey: keys[1]), snapshot)
        }
        for entry in [entries[1], entries[3]] {
            XCTAssertThrowsError(
                try model.importPGN(
                    read: { entry.pgn },
                    confirm: {
                        XCTFail("Reject before replacing a live game")
                        return true
                    })
            ) { error in
                XCTAssertEqual(error as? PGNImportError, .conflictingAdjudication)
            }
            XCTAssertEqual(defaults.data(forKey: keys[0]), bytes)
            XCTAssertEqual(defaults.data(forKey: keys[1]), snapshot)
        }
        let valid = ArchivedGame(
            id: UUID().uuidString, playedAt: Date(), result: "Timeout",
            timeControl: nil, pgn: "[FEN \"\(cases[0].0)\"]\n1/2-1/2")
        model.loadArchivedGame(valid)
        XCTAssertNil(model.storageError)
        XCTAssertEqual(model.result?.kind, "timeoutWithInsufficientMaterial")
        XCTAssertEqual(defaults.data(forKey: keys[0]), bytes)
        XCTAssertEqual(defaults.data(forKey: keys[1]), snapshot)
    }

    @MainActor
    func testImportReadsOnceAndRoundTripsThroughPGNFile() async throws {
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        var reads = 0
        try model.importPGN(
            read: {
                reads += 1
                return "1. e4{note}e5 (1... c5) 2. Nf3 *"
            },
            confirm: {
                XCTFail("No game in progress"); return false
            })
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(model.record.sanMoves, ["e4", "e5", "Nf3"])
        XCTAssertEqual(model.humanColor, .black)
        let fen = model.position.fen
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pgn")
        defer { try? FileManager.default.removeItem(at: file) }
        try model.annotatedPGN.write(to: file, atomically: true, encoding: .utf8)
        let other = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        try other.importPGN(read: { try String(contentsOf: file, encoding: .utf8) }, confirm: { true })
        XCTAssertEqual(other.position.fen, fen)
        XCTAssertEqual(other.record.sanMoves, model.record.sanMoves)
        other.loadPosition(try XCTUnwrap(Position(fen: fen)))
        XCTAssertEqual(other.position.fen, fen)
        XCTAssertEqual(try PGNImporter.importGame(other.annotatedPGN).game.start.fen, fen)
    }

    @MainActor
    func testErrorsAndCancellationPreserveCurrentGame() async throws {
        let active = try PGNImporter.importGame("1. d4 d5 *").game
        let model = GameModel(competitive: false, record: active, human: .white) { _ in }
        model.reviewMove(1)
        let before = model.position.fen
        let invalid: [String?] = [
            nil, "", " \r\n", "{only}", "1.", "1. e4 e4", "1.e4 ep", "1.e4 1.d5", "[FEN \"bad\"]\n*",
            "1. e4 {unfinished", "1. e4 (1. d4", "1. e4 * garbage",
            "[Result \"1-0\"]\n1. e4 0-1", "1. f3 e5 2. g4 Qh4# 1-0",
            "1. e4 1-0\n[Event \"Next\"]", "1.e4 1...", "1. e4 e5 2. *",
            "1.e4 $", "1.e4 $256", "1.e4 $bad", "1.e4 $1a",
            "[FEN \"4k3/8/8/8/8/8/4P3/4K3 w - - bad 1\"]\n*",
        ]
        for source in invalid {
            XCTAssertThrowsError(
                try model.importPGN(
                    read: { source },
                    confirm: {
                        XCTFail("Validate before asking to replace"); return true
                    }))
            XCTAssertEqual(model.position.fen, before)
            XCTAssertEqual(model.record.sanMoves, active.sanMoves)
        }
        var prompts = 0
        try model.importPGN(
            read: { "1. c4 *" },
            confirm: {
                prompts += 1; return false
            })
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(model.position.fen, before)
        XCTAssertEqual(model.record.sanMoves, active.sanMoves)
        try model.importPGN(
            read: { "1. c4 *" },
            confirm: {
                prompts += 1; return true
            })
        XCTAssertEqual(prompts, 2)
        XCTAssertFalse(model.isReviewing)
        XCTAssertEqual(model.record.sanMoves, ["c4"])
    }

    @MainActor
    func testPendingMoveBlocksReadAndPromptRevalidatesGame() async throws {
        let settings = AppSettings.shared
        let saved = settings.confirmMove
        defer { settings.confirmMove = saved }
        settings.confirmMove = true
        let active = try PGNImporter.importGame("1. e4 e5 *").game
        let model = GameModel(competitive: false, record: active, human: .white) { _ in }
        let from = try XCTUnwrap(Sq.parse("g1"))
        let to = try XCTUnwrap(Sq.parse("f3"))
        try model.importPGN(
            read: { "1. c4 *" },
            confirm: {
                model.tap(from)
                model.tap(to)
                return true
            })
        XCTAssertNotNil(model.pendingMove)
        XCTAssertFalse(model.canImportGame)
        try model.importPGN(
            read: {
                XCTFail("Read with pending move"); return nil
            }, confirm: { true })
        XCTAssertEqual(model.record.sanMoves, ["e4", "e5"])
        model.cancelPendingMove()
        try model.importPGN(
            read: { "1. c4 *" },
            confirm: {
                model.newLocalGame()
                return true
            })
        XCTAssertTrue(model.isLocalTwoPlayer)
        XCTAssertTrue(model.record.moves.isEmpty)
    }

    @MainActor
    func testSavedGameRestoresAnnotationsAndReadsOlderSnapshots() async throws {
        let defaults = UserDefaults.standard
        let keys = ["savedCurrentGame", "interruptedMatch.v1", "boardAnnotations.v1"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        let model = GameModel(competitive: false)
        try model.importPGN(read: { "1.e4! {note} e5 *" }, confirm: { true })
        let snapshot = try XCTUnwrap(defaults.data(forKey: "savedCurrentGame"))
        for invalid in ["1.e4 ep", "1.e4 1.d5"] {
            XCTAssertThrowsError(
                try model.importPGN(
                    read: { invalid },
                    confirm: {
                        XCTFail("Invalid PGN must not prompt"); return true
                    }))
            XCTAssertEqual(defaults.data(forKey: "savedCurrentGame"), snapshot)
        }
        let restored = GameModel(competitive: false)
        XCTAssertEqual(restored.record.sanMoves, ["e4", "e5"])
        XCTAssertTrue(restored.annotatedPGN.contains("1. e4 $1 {note} e5 *"))
        XCTAssertEqual(
            try PGNImporter.importGame(restored.annotatedPGN).game.pgnAnnotations,
            model.record.pgnAnnotations)

        for version in [1, 2] {
            let old = #"{"version":\#(version),"humanColor":0,"moves":["e2e4","e7e5"]}"#
            defaults.set(Data(old.utf8), forKey: "savedCurrentGame")
            let legacy = GameModel(competitive: false)
            XCTAssertEqual(legacy.record.sanMoves, ["e4", "e5"])
            XCTAssertTrue(legacy.record.pgnAnnotations.isEmpty)
        }
    }

    @MainActor
    func testLibraryKeepsDistinctNotesAndGlyphsButDeduplicatesReimports() async throws {
        let defaults = UserDefaults.standard
        let keys = [
            "archivedGames.v1", "archivedGames.v2", "savedCurrentGame", "interruptedMatch.v1", "boardAnnotations.v1",
        ]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        let variants = ["1.e4! {first} e5 1-0", "1.e4! {second} e5 1-0", "1.e4? {second} e5 1-0"]
        for _ in 0..<2 {
            let model = GameModel(competitive: false)
            for source in variants {
                try model.importPGN(read: { source }, confirm: { true })
            }
        }
        let reopened = GameModel(competitive: false)
        XCTAssertEqual(reopened.archivedGames.count, variants.count)
        XCTAssertEqual(Set(reopened.archivedGames.map(\.id)).count, variants.count)
        var notes = Set<String>()
        for entry in reopened.archivedGames {
            reopened.loadArchivedGame(entry)
            notes.insert(reopened.record.pgnAnnotations[1]?.joined(separator: " ") ?? "")
            let exported = reopened.annotatedPGN
            try reopened.importPGN(read: { exported }, confirm: { true })
        }
        XCTAssertEqual(notes, Set(["$1 {first}", "$1 {second}", "$2 {second}"]))
        XCTAssertEqual(reopened.archivedGames.count, variants.count)
    }

    @MainActor
    func testOnlyLegacyLibraryAcceptsPairNumberingFromBlackFEN() async throws {
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        let header = "[SetUp \"1\"]\n[FEN \"4k3/8/8/8/8/8/4P3/4K3 b - - 0 7\"]\n\n"
        for moves in ["1. Kd7 1-0", "1. Kd7 e4 2. Ke6 e5 1-0"] {
            let pgn = header + moves
            XCTAssertThrowsError(try PGNImporter.importGame(pgn))
            XCTAssertThrowsError(
                try model.importPGN(
                    read: { pgn },
                    confirm: {
                        XCTFail("Untrusted PGN must fail before replacement"); return true
                    }))
            let legacy = ArchivedGame(
                id: "legacy", playedAt: Date(), result: "White wins.",
                timeControl: nil, pgn: pgn)
            model.loadArchivedGame(legacy)
            XCTAssertEqual(model.record.sanMoves.first, "Kd7")
            XCTAssertEqual(model.result?.winner, .white)
            XCTAssertTrue(model.annotatedPGN.contains("7... Kd7"))
            XCTAssertEqual(try PGNImporter.importGame(model.annotatedPGN).game.current.fen, model.position.fen)
        }
        XCTAssertEqual(model.record.sanMoves, ["Kd7", "e4", "Ke6", "e5"])
        XCTAssertTrue(model.annotatedPGN.contains("7... Kd7 8. e4 Ke6 9. e5"))
        let before = model.position.fen
        for (moves, version) in [
            ("1. Kd7 1-0", 2 as Int?), ("1. Kd5 1-0", nil),
            ("1. Kd7 e4 3. Ke6 1-0", nil), ("1. Kd7 8. e4 1-0", nil),
        ] {
            let entry = ArchivedGame(
                id: "invalid", playedAt: Date(), result: "White wins.",
                timeControl: nil, pgn: header + moves, pgnVersion: version)
            model.loadArchivedGame(entry)
            XCTAssertNotNil(model.storageError)
            XCTAssertEqual(model.position.fen, before)
        }
    }

    @MainActor
    func testLegacyDrawNeedsVerifiedReasonAndRespectsExplicitOutcome() async throws {
        let model = GameModel(competitive: false, record: GameRecord(), human: .white) { _ in }
        func archive(_ pgn: String) -> ArchivedGame {
            ArchivedGame(
                id: UUID().uuidString, playedAt: Date(), result: "Draw by threefold repetition.",
                timeControl: nil, pgn: pgn)
        }
        let repetition = "Nf3 Nf6 Ng1 Ng8 Nf3 Nf6 Ng1 Ng8 1/2-1/2"
        model.loadArchivedGame(archive(repetition))
        XCTAssertEqual(model.result?.kind, "threefoldRepetition")
        XCTAssertNil(model.flaggedColor)
        XCTAssertEqual(try PGNImporter.importGame(model.annotatedPGN).game.result, model.result)

        let unverified = "1.e4 e5 1/2-1/2"
        model.loadArchivedGame(archive(unverified))
        XCTAssertEqual(model.result?.kind, "recorded")
        XCTAssertFalse(model.isHumanTurn)
        XCTAssertNil(model.flaggedColor)
        XCTAssertEqual(try PGNImporter.importGame(unverified).game.result?.kind, "recorded")
        model.loadArchivedGame(archive("[EpsilonAdjudication \"drawAgreed\"]\n" + unverified))
        XCTAssertEqual(model.result?.kind, "drawAgreed")
        model.loadArchivedGame(archive("1.e4 e5 1-0"))
        XCTAssertEqual(model.result?.winner, .white)
        XCTAssertEqual(model.result?.kind, "recorded")
    }

    @MainActor
    func testRealLibraryStoresDistinctScoresAndNativeResignation() async throws {
        let defaults = UserDefaults.standard
        let keys = ["archivedGames.v1", "archivedGames.v2", "savedCurrentGame", "interruptedMatch.v1"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        let model = GameModel(competitive: false)
        for score in ["1-0", "0-1", "1/2-1/2"] {
            try model.importPGN(read: { "1. e4 e5 " + score }, confirm: { true })
            XCTAssertFalse(model.isHumanTurn)
            XCTAssertEqual(model.result?.kind, "recorded")
            XCTAssertNil(defaults.data(forKey: "savedCurrentGame"))
        }
        try model.importPGN(read: { "1. e4 e5 *" }, confirm: { true })
        let snapshot = try XCTUnwrap(defaults.data(forKey: "savedCurrentGame"))
        let library = defaults.data(forKey: "archivedGames.v2")
        XCTAssertThrowsError(try model.importPGN(read: { "1. e4 e5 2." }, confirm: { true }))
        try model.importPGN(read: { "1. d4 1-0" }, confirm: { false })
        XCTAssertEqual(defaults.data(forKey: "savedCurrentGame"), snapshot)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), library)
        model.resign()
        XCTAssertEqual(model.result?.kind, "resignation")
        XCTAssertNil(defaults.data(forKey: "savedCurrentGame"))
        let stored = try XCTUnwrap(defaults.data(forKey: "archivedGames.v2"))
        let reopened = GameModel(competitive: false)
        XCTAssertEqual(reopened.archivedGames.count, 4)
        var scores = Set<String>()
        for entry in reopened.archivedGames {
            reopened.loadArchivedGame(entry)
            XCTAssertFalse(reopened.isHumanTurn)
            XCTAssertEqual(reopened.result?.description, entry.result)
            XCTAssertEqual(reopened.record.sanMoves, ["e4", "e5"])
            let exported = try PGNImporter.importGame(reopened.annotatedPGN)
            XCTAssertEqual(exported.game.result, reopened.result)
            if reopened.result?.kind == "recorded" {
                scores.insert(exported.resultToken)
            } else {
                XCTAssertEqual(reopened.result, model.result)
                XCTAssertEqual(exported.resultToken, "0-1")
            }
        }
        XCTAssertEqual(scores, Set(["1-0", "0-1", "1/2-1/2"]))
        let legacy = ArchivedGame(
            id: Position.startFEN + "|e2e4 e7e5|resignation",
            playedAt: Date(), result: "White resigns. Black wins.",
            timeControl: nil, pgn: "1. e4 e5 0-1")
        reopened.loadArchivedGame(legacy)
        XCTAssertEqual(reopened.result, model.result)
        XCTAssertEqual(defaults.data(forKey: "archivedGames.v2"), stored)
    }

    @MainActor
    func testCompetitiveAndPromotionBlockEvenReadingClipboard() async throws {
        let settings = AppSettings.shared
        let saved = settings.autoQueen
        defer { settings.autoQueen = saved }
        settings.autoQueen = false
        let start = try XCTUnwrap(Position(fen: "4k3/P7/8/8/8/8/8/4K3 w - - 0 1"))
        let promoting = GameModel(competitive: false, record: GameRecord(start: start), human: .white) { _ in }
        promoting.tap(try XCTUnwrap(Sq.parse("a7")))
        promoting.tap(try XCTUnwrap(Sq.parse("a8")))
        XCTAssertNotNil(promoting.promotionChoices)
        for model in [promoting, GameModel(competitive: true, record: GameRecord())] {
            let before = model.position.fen
            XCTAssertFalse(model.canImportGame)
            try model.importPGN(
                read: {
                    XCTFail("Unexpected clipboard read"); return "1. e4 *"
                },
                confirm: {
                    XCTFail("Unexpected confirmation"); return true
                })
            XCTAssertEqual(model.position.fen, before)
        }
        XCTAssertNotNil(promoting.promotionChoices)
    }
}
#endif
