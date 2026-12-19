#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class DrawOfferTests: XCTestCase {
    private let screenshot = "8/1B4k1/8/8/3K4/8/n7/8 w - - 0 1"
    private let remoteEnding = "6k1/8/1R6/8/3K4/8/n7/8 b - - 0 1"
    private let before = "6k1/1B6/8/8/3K4/8/n7/8 b - - 0 1"

    @MainActor
    private func game(_ fen: String, competitive: Bool = false,
                      test: (GameModel, (String) throws -> Void) throws -> Void) throws {
        let settings = AppSettings.shared
        let saved = (settings.engineChoice, settings.allowTakebacks, settings.onlineDrawProbes, settings.soundsEnabled)
        defer { (settings.engineChoice, settings.allowTakebacks, settings.onlineDrawProbes, settings.soundsEnabled) = saved }
        settings.engineChoice = .epsilon
        settings.allowTakebacks = true
        settings.onlineDrawProbes = false
        settings.soundsEnabled = false
        var reply: GameModel.ReplyHandler?
        let start = try XCTUnwrap(Position(fen: fen))
        let model = GameModel(competitive: competitive, record: GameRecord(start: start), human: .white) {
            reply = $0
        }
        try test(model) { uci in
            let move = try XCTUnwrap(model.position.legalMoves().first { $0.uci == uci })
            let finish = try XCTUnwrap(reply)
            finish(Decision(move: move, san: model.position.san(move), source: .quiet,
                            summary: "", notes: [], line: "", evaluation: nil))
        }
    }

    @MainActor
    func testPlayerOfferAtLoadedPosition() async throws {
        try game(screenshot) { model, _ in
            XCTAssertNil(model.epsilonOffer)
            model.offerDraw()
            XCTAssertEqual(model.result?.kind, "drawAgreed")
        }
        try game("8/8/8/8/8/8/B7/K1k1n3 w - - 0 1", competitive: true) { model, _ in
            XCTAssertFalse(model.canOfferDraw)
            model.offerDraw()
            XCTAssertNil(model.result)
        }
        try game("3N1K1k/7b/8/8/8/8/8/8 w - - 0 1") { model, _ in
            model.offerDraw()
            XCTAssertNil(model.result)
            XCTAssertNotNil(model.drawOfferReply)
        }
        try game("8/8/8/8/8/8/Q7/K1k5 w - - 0 1") { model, _ in
            model.offerDraw()
            XCTAssertNil(model.result)
            XCTAssertNotNil(model.drawOfferReply)
        }
    }

    @MainActor
    func testHumanDecidesOnce() async throws {
        for accept in [false, true] {
            try game(before) { model, reply in
                XCTAssertNil(model.epsilonOffer)
                try reply("g8g7")
                let offer = try XCTUnwrap(model.epsilonOffer)
                XCTAssertNil(model.result)
                model.answerDraw(offer, accept: accept)
                XCTAssertNil(model.epsilonOffer)
                if accept {
                    XCTAssertEqual(model.result?.kind, "drawAgreed")
                } else {
                    model.answerDraw(offer, accept: true)
                    XCTAssertNil(model.result)
                    model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "d4d5" }))
                    try reply("g7g8")
                    XCTAssertNil(model.epsilonOffer)
                    XCTAssertNil(model.result)
                }
            }
        }
    }

    @MainActor
    func testConsentRequiredAtRequestAndResponse() async throws {
        try game(remoteEnding) { model, reply in
            var request: GameModel.ProbeReply?
            model.onlineProbeOverride = { position, finish in
                XCTAssertEqual(position.fen, "8/6k1/1R6/8/3K4/8/n7/8 w - - 1 2")
                request = finish
            }
            try reply("g8g7")
            XCTAssertNil(request)
            AppSettings.shared.onlineDrawProbes = true
            model.offerDraw()
            let finish = try XCTUnwrap(request)
            AppSettings.shared.onlineDrawProbes = false
            finish(true)
            XCTAssertFalse(model.isConsideringDraw)
            XCTAssertNil(model.result)
        }
        try game(screenshot) { model, _ in
            AppSettings.shared.onlineDrawProbes = true
            model.onlineProbeOverride = { _, _ in XCTFail("Local result available") }
            model.offerDraw()
            XCTAssertEqual(model.result?.kind, "drawAgreed")
        }
    }

    @MainActor
    func testReenablingCannotReviveOnlineOffers() async throws {
        for playerOffered in [false, true] {
            try game(remoteEnding) { model, reply in
                var delayed: GameModel.ProbeReply?
                model.onlineProbeOverride = { _, finish in delayed = finish }
                AppSettings.shared.onlineDrawProbes = !playerOffered
                try reply("g8g7")
                if playerOffered {
                    AppSettings.shared.onlineDrawProbes = true
                    model.offerDraw()
                    XCTAssertTrue(model.isConsideringDraw)
                }
                let old = try XCTUnwrap(delayed)
                AppSettings.shared.onlineDrawProbes = false
                XCTAssertFalse(model.isConsideringDraw)
                AppSettings.shared.onlineDrawProbes = true
                old(true) // Transport ignores cancellation.
                XCTAssertNil(model.epsilonOffer)
                XCTAssertNil(model.result)
                XCTAssertTrue(model.isHumanTurn)
            }
        }
    }

    @MainActor
    func testRevokedCallbackCannotClearNewProbeOrAffectOfflinePlay() async throws {
        try game(remoteEnding) { model, reply in
            var delayed: GameModel.ProbeReply?
            model.onlineProbeOverride = { _, finish in delayed = finish }
            AppSettings.shared.onlineDrawProbes = true
            try reply("g8g7")
            let old = try XCTUnwrap(delayed)
            AppSettings.shared.onlineDrawProbes = false
            AppSettings.shared.onlineDrawProbes = true
            delayed = nil
            model.offerDraw()
            let fresh = try XCTUnwrap(delayed)
            old(true)
            XCTAssertTrue(model.isConsideringDraw)
            XCTAssertNil(model.epsilonOffer)
            fresh(false)
            XCTAssertFalse(model.isConsideringDraw)
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "d4d5" }))
            XCTAssertEqual(model.record.moves.count, 2)
            AppSettings.shared.onlineDrawProbes = false
            model.loadPosition(try XCTUnwrap(Position(fen: screenshot)))
            old(true)
            model.offerDraw()
            XCTAssertEqual(model.result?.kind, "drawAgreed")
        }
    }

    @MainActor
    func testSupersededProbeAndExpiredPlayerOffer() async throws {
        try game(remoteEnding) { model, reply in
            var probes: [GameModel.ProbeReply] = []
            AppSettings.shared.onlineDrawProbes = true
            model.onlineProbeOverride = { _, finish in probes.append(finish) }
            try reply("g8g7")
            model.offerDraw()
            XCTAssertEqual(probes.count, 2)
            probes.first?(true)
            XCTAssertNil(model.epsilonOffer)
            XCTAssertTrue(model.isConsideringDraw)
            model.play(try XCTUnwrap(model.position.legalMoves().first { $0.uci == "d4d5" }))
            probes.last?(true)
            XCTAssertNil(model.result)
            try reply("g7g8")
            let late = try XCTUnwrap(probes.last)
            model.undo()
            XCTAssertEqual(model.record.moves.count, 1)
            late(true)
            XCTAssertNil(model.epsilonOffer)
            XCTAssertNil(model.result)
        }
    }

    @MainActor
    func testReplacementAndCompetition() async throws {
        try game(remoteEnding) { model, reply in
            var late: GameModel.ProbeReply?
            AppSettings.shared.onlineDrawProbes = true
            model.onlineProbeOverride = { _, finish in late = finish }
            try reply("g8g7")
            let finish = try XCTUnwrap(late)
            model.loadPosition(model.position)
            finish(true)
            XCTAssertNil(model.epsilonOffer)
        }
        try game(remoteEnding, competitive: true) { model, reply in
            AppSettings.shared.onlineDrawProbes = true
            model.onlineProbeOverride = { _, _ in XCTFail("Competitive probe") }
            try reply("g8g7")
            XCTAssertNil(model.epsilonOffer)
        }
    }
}
#endif
