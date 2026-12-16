import XCTest
@testable import ChessCore

final class AccuracyCalibrationTests: XCTestCase {
    private let calibration = AccuracyCalibration(
        status: "calibrated",
        expectedScoreSlopePerCP: 0.004
    )

    func testBundledCalibrationResourceIsLoadable() {
        XCTAssertNotNil(AccuracyCalibration.current)
        XCTAssertEqual(AccuracyCalibration.current?.schema_version, 1)
    }

    func testExpectedScoreIsSymmetricAroundEquality() {
        XCTAssertEqual(calibration.expectedScore(centipawns: 0)!, 0.5, accuracy: 1e-12)
        let white = calibration.expectedScore(centipawns: 250)!
        let black = calibration.expectedScore(centipawns: -250)!
        XCTAssertEqual(white + black, 1.0, accuracy: 1e-12)
    }

    func testExpectedScoreIsMonotonicAndClamped() {
        let low = calibration.expectedScore(centipawns: -1_000)!
        let middle = calibration.expectedScore(centipawns: 0)!
        let high = calibration.expectedScore(centipawns: 1_000)!
        XCTAssertLessThan(low, middle)
        XCTAssertLessThan(middle, high)
        XCTAssertEqual(high, calibration.expectedScore(centipawns: 5_000)!)
        XCTAssertEqual(low, calibration.expectedScore(centipawns: -5_000)!)
    }

    func testImprovingMoveRetainsFullExpectedScore() {
        let retention = calibration.moveRetention(beforeCentipawns: 100, afterCentipawns: -100)
        XCTAssertEqual(retention!, 100, accuracy: 1e-10)
    }

    func testMoveRetentionPenalizesExpectedScoreLoss() {
        let retention = calibration.moveRetention(beforeCentipawns: 100, afterCentipawns: 300)!
        XCTAssertGreaterThanOrEqual(retention, 0)
        XCTAssertLessThan(retention, 100)
    }

    func testGameAccuracyUsesHarmonicMean() {
        let score = calibration.gameAccuracy(positionEvaluations: [0, 0, 0])
        XCTAssertEqual(score, 100)
    }

    func testMissingEvaluationsAreOmitted() {
        let score = calibration.gameAccuracy(positionEvaluations: [0, nil, 100, 100])
        XCTAssertNotNil(score)
    }

    func testPendingCalibrationCannotProduceAnAccuracyScore() {
        let pending = AccuracyCalibration(status: "pending", expectedScoreSlopePerCP: nil)
        XCTAssertFalse(pending.isUsable)
        XCTAssertNil(pending.gameAccuracy(positionEvaluations: [0, 0]))
    }

    func testCalibrationFromAnotherEngineRevisionIsRejected() {
        let stale = AccuracyCalibration(
            status: "calibrated",
            expectedScoreSlopePerCP: 0.004,
            engineSourceRevision: "different-engine-revision"
        )
        XCTAssertFalse(stale.isUsable)
        XCTAssertNil(stale.gameAccuracy(positionEvaluations: [0, 0]))
    }

    func testCalibrationFromAnotherDepthIsRejected() {
        let stale = AccuracyCalibration(
            status: "calibrated",
            expectedScoreSlopePerCP: 0.004,
            engineDepth: 8
        )
        XCTAssertFalse(stale.isUsable)
        XCTAssertNil(stale.gameAccuracy(positionEvaluations: [0, 0]))
    }

    func testNoComparableMovesProducesNoScore() {
        XCTAssertNil(calibration.gameAccuracy(positionEvaluations: [nil, nil]))
        XCTAssertNil(calibration.gameAccuracy(positionEvaluations: [0]))
    }
}
