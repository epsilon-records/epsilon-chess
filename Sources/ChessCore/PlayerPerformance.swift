import Foundation

/// Descriptive statistics, not an IQ score or calibrated ability rating.
public struct PlayerPerformance: Sendable {
    public let sampleCount: Int
    public let meanPawnLoss: Double?
    public let medianPawnLoss: Double?

    /// Inputs must be comparable mover-relative numeric evaluations, in pawns.
    /// Missing and non-finite observations are excluded.
    public init(pawnLosses: [Double?]) {
        let values = pawnLosses.compactMap { $0 }.filter { $0.isFinite && $0 >= 0 }.sorted()
        sampleCount = values.count
        if values.isEmpty {
            meanPawnLoss = nil
            medianPawnLoss = nil
        } else {
            meanPawnLoss = values.reduce(0.0) { $0 + $1 / Double(values.count) }
            let middle = values.count / 2
            medianPawnLoss =
                values.count.isMultiple(of: 2)
                ? values[middle - 1] / 2 + values[middle] / 2 : values[middle]
        }
    }
}
