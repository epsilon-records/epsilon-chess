#if os(macOS)
import ChessCore
import XCTest
@testable import EpsilonChessApp

final class CaptureFanTests: XCTestCase {
    @MainActor
    func testFansKeepAllCopiesAndSeparateTypesAtBothWindowSizes() async {
        let full: [PieceKind] =
            [.queen, .rook, .bishop, .knight, .pawn, .rook, .knight, .bishop]
            + Array(repeating: .pawn, count: 7)
        let samples: [[PieceKind]] = [
            [], [.pawn], [.rook, .pawn, .rook], [.queen, .queen, .knight],
            full, Array(repeating: .queen, count: 9) + [.rook, .rook, .bishop, .bishop, .knight, .knight],
        ]
        for size in [CGSize(width: 960, height: 700), CGSize(width: 1240, height: 820)] {
            let columns = GameColumns(
                size: CGSize(width: size.width, height: size.height - 54 - GameColumns.headerHeight))
            let width = (columns.board - 8) / 2
            for side in PieceColor.allCases {
                for sample in samples {
                    let fan = CaptureFan(sample.map { Piece($0, side.opposite) })
                    let slots = fan.slots(width: width)
                    XCTAssertEqual(slots.map { $0.piece.kind.rawValue }, sample.map(\.rawValue).sorted())
                    for slot in slots {
                        XCTAssertGreaterThanOrEqual(slot.center - slot.size / 2, 4)
                        XCTAssertLessThanOrEqual(slot.center + slot.size / 2, width - 4)
                    }
                    for (left, right) in zip(slots, slots.dropFirst()) {
                        let step = right.center - left.center
                        if left.piece == right.piece {
                            XCTAssertGreaterThanOrEqual(step, 8)
                            XCTAssertLessThan(step, left.size / 2)
                        } else {
                            XCTAssertGreaterThan(step, left.size + 3)
                        }
                    }
                }
            }
        }
    }

    func testLabelsGroupCopiesIncludingCapturedPromotions() {
        let fan = CaptureFan([Piece(.queen, .white), Piece(.pawn, .white), Piece(.queen, .white)])
        XCTAssertEqual(fan.label(for: .black), "Captured by Black: 1 pawn, 2 queens")
        XCTAssertEqual(CaptureFan([]).label(for: .white), "Captured by White: none")
    }

    @MainActor
    func testPromotedQueenAppearsOnlyAfterItsCaptureInLivePlayAndReview() async throws {
        let start = try XCTUnwrap(Position(fen: "1r5k/P7/8/8/8/8/7K/1r6 w - - 0 1"))
        var game = GameRecord(start: start)
        for uci in ["a7b8q", "b1b8", "h2g3"] {
            let move = try XCTUnwrap(game.current.legalMoves().first { $0.uci == uci })
            XCTAssertTrue(game.play(move))
        }
        let model = GameModel(competitive: false, record: game)
        for ply: Int? in [nil, 2, 1, 0, nil] {
            model.reviewMove(ply)
            let summary = CaptureSummary(record: game, ply: model.reviewPly ?? game.moves.count)
            for width: CGFloat in [221, 322] {
                let slots = CaptureFan(summary.pieces(for: .black)).slots(width: width)
                XCTAssertEqual(slots.map(\.piece), (ply ?? 3) >= 2 ? [Piece(.queen, .white)] : [])
            }
        }
    }

    #if DEBUG
    @MainActor
    func testCrowdedGameUsesActualCapturesThroughTheSelectedMove() async throws {
        var record = GameRecord()
        for uci in HistoryCapture.crowdedMoves {
            let move = try XCTUnwrap(record.current.legalMoves().first { $0.uci == uci }, uci)
            XCTAssertTrue(record.play(move))
        }
        let model = GameModel(competitive: false, record: record)
        for ply: Int? in [nil, 57, 0, 4, 56, nil] {
            model.reviewMove(ply)
            XCTAssertEqual(model.reviewPly, ply)
            let summary = CaptureSummary(record: record, ply: ply ?? record.moves.count)
            let white = summary.pieces(for: .white)
            let black = summary.pieces(for: .black)
            switch ply {
            case 0: XCTAssertTrue(summary.isEmpty)
            case 4: XCTAssertEqual(black, [Piece(.pawn, .white)])
            case 56: XCTAssertEqual(white.count, 14)
            default:
                XCTAssertEqual(white.count, 15)
                XCTAssertEqual(black.count, 14)
                XCTAssertEqual(summary.lead(for: .white), 5)
                XCTAssertEqual(
                    CaptureFan(white).label(for: .white),
                    "Captured by White: 8 pawns, 2 knights, 2 bishops, 2 rooks, 1 queen")
            }
        }
    }
    #endif
}
#endif
