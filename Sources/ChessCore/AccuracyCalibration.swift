import Foundation

private final class AccuracyCalibrationBundleToken {}

/// A versioned, empirically fitted mapping from Epsilon Engine centipawns to expected score.
public struct AccuracyCalibration: Decodable, Sendable {
    public let schema_version: Int
    public let status: String
    public let expected_score_slope_per_cp: Double?
    public let centipawn_clamp: Int?
    public let engine_depth: Int?
    public let engine_source_revision: String?

    enum CodingKeys: String, CodingKey {
        case schema_version
        case status
        case expected_score_slope_per_cp
        case centipawn_clamp
        case engine_depth
        case engine_source_revision
    }

    public init(status: String, expectedScoreSlopePerCP: Double?, centipawnClamp: Int = 1_000, engineDepth: Int = 4, engineSourceRevision: String = "test-build") {
        schema_version = 1
        self.status = status
        expected_score_slope_per_cp = expectedScoreSlopePerCP
        centipawn_clamp = centipawnClamp
        engine_depth = engineDepth
        engine_source_revision = engineSourceRevision
    }

    /// The bundled model. A pending, malformed or unsupported model is deliberately unavailable.
    public static let current: AccuracyCalibration? = {
        let frameworkBundle = Bundle(for: AccuracyCalibrationBundleToken.self)
        let mainResourceURL = Bundle.main.resourceURL?.appendingPathComponent(
            "EpsilonChess_ChessCore.bundle", isDirectory: true
        )
        let mainResourceBundle = mainResourceURL.flatMap { Bundle(url: $0) }
        var resourceURL = frameworkBundle.url(
            forResource: "accuracy-calibration", withExtension: "json"
        )
        if resourceURL == nil {
            resourceURL = mainResourceBundle?.url(
                forResource: "accuracy-calibration", withExtension: "json"
            )
        }
        #if SWIFT_PACKAGE
        // Bundle.module is generated with build-machine paths. Never touch it from
        // an installed .app: a missing packaged resource must fail closed, not trap.
        if resourceURL == nil && Bundle.main.bundleURL.pathExtension != "app" {
            resourceURL = Bundle.module.url(
                forResource: "accuracy-calibration", withExtension: "json"
            )
        }
        #endif
        guard let resourceURL,
              let data = try? Data(contentsOf: resourceURL) else { return nil }
        return try? JSONDecoder().decode(AccuracyCalibration.self, from: data)
    }()

    private static var buildSourceRevision: String {
        Bundle.main.infoDictionary?["EpsilonEngineSourceRevision"] as? String ?? "test-build"
    }

    public var isUsable: Bool {
        schema_version == 1 &&
        status == "calibrated" &&
        (expected_score_slope_per_cp ?? 0) > 0 &&
        (expected_score_slope_per_cp ?? 0).isFinite &&
        (centipawn_clamp ?? 0) > 0 &&
        engine_depth == 4 &&
        engine_source_revision == Self.buildSourceRevision
    }

    /// Expected game score for the side to move, in [0, 1].
    public func expectedScore(centipawns: Double) -> Double? {
        guard isUsable, let slope = expected_score_slope_per_cp,
              let clamp = centipawn_clamp else { return nil }
        let exponent = -slope * max(-Double(clamp), min(Double(clamp), centipawns))
        if exponent >= 0 {
            let e = exp(-exponent)
            return e / (1 + e)
        }
        return 1 / (1 + exp(exponent))
    }

    /// Percentage of the mover's calibrated expected score retained after one move.
    /// The after score is from the opponent-to-move perspective.
    public func moveRetention(beforeCentipawns: Double, afterCentipawns: Double) -> Double? {
        guard let before = expectedScore(centipawns: beforeCentipawns),
              let afterForMover = expectedScore(centipawns: -afterCentipawns),
              before > 0 else { return nil }
        return max(0, min(100, 100 * min(1, afterForMover / before)))
    }

    /// Harmonic mean of rated move-retention values. Missing/mate evaluations are omitted.
    public func gameAccuracy(positionEvaluations: [Double?]) -> Int? {
        guard isUsable, positionEvaluations.count >= 2 else { return nil }
        var reciprocalTotal = 0.0
        var ratedCount = 0
        for index in 0..<(positionEvaluations.count - 1) {
            guard let before = positionEvaluations[index],
                  let after = positionEvaluations[index + 1],
                  let retention = moveRetention(beforeCentipawns: before, afterCentipawns: after),
                  retention > 0 else { continue }
            reciprocalTotal += 1 / retention
            ratedCount += 1
        }
        guard ratedCount > 0, reciprocalTotal > 0 else { return nil }
        return Int((Double(ratedCount) / reciprocalTotal).rounded())
    }
}
