import Foundation
import ChessCore

struct EngineMatchSide: Codable, Equatable, Sendable {
    var choice: EngineChoice
    var executablePath: String
    /// The name the engine gave when it was last checked.
    var reportedName: String? = nil

    var name: String {
        guard choice == .external else { return "Epsilon Engine" }
        if let reportedName { return reportedName }
        let name = URL(fileURLWithPath: executablePath).lastPathComponent
        return name.isEmpty ? "External UCI" : name
    }
}

struct EngineMatchSettings: Codable, Equatable, Sendable {
    var firstEngine: EngineMatchSide
    var secondEngine: EngineMatchSide
    var games: Int
    var firstEngineStartsWhite: Bool
    var minutes: Double
    var increment: Double
    var useOpeningBook: Bool
    var eloLimit: Int? = nil
    // Older saved settings and reports omit this option and advance automatically.
    var pauseAfterGame: Bool? = nil

    var includesEpsilon: Bool {
        firstEngine.choice == .epsilon || secondEngine.choice == .epsilon
    }

    // Older reports may contain an unused play preference.
    var effectiveEloLimit: Int? { includesEpsilon ? eloLimit : nil }

    static func defaults(externalPath: String = "") -> EngineMatchSettings {
        EngineMatchSettings(
            firstEngine: EngineMatchSide(choice: .epsilon, executablePath: ""),
            secondEngine: EngineMatchSide(choice: .epsilon, executablePath: externalPath),
            games: 2,
            firstEngineStartsWhite: true,
            minutes: 3,
            increment: 2,
            useOpeningBook: true
        )
    }

    var timeControl: TimeControl {
        TimeControl(minutes: minutes, increment: increment)
    }
}

struct EngineMatchGameReport: Codable, Identifiable, Sendable {
    let id: String
    let gameNumber: Int
    let firstEngine: String
    let secondEngine: String
    let firstEngineColor: String
    let resultCode: String
    let playedAt: Date
    let pgn: String

    var firstEngineScore: Double {
        switch resultCode {
        case "1-0": return firstEngineColor == "White" ? 1 : 0
        case "0-1": return firstEngineColor == "Black" ? 1 : 0
        case "1/2-1/2": return 0.5
        default: return 0
        }
    }
}

struct EngineMatchReport: Codable, Identifiable, Sendable {
    let id: String
    let startedAt: Date
    let completedAt: Date
    let settings: EngineMatchSettings
    let games: [EngineMatchGameReport]

    var firstEngineWins: Int { games.filter { $0.firstEngineScore == 1 }.count }
    var secondEngineWins: Int { games.filter { $0.firstEngineScore == 0 }.count }
    var draws: Int { games.filter { $0.firstEngineScore == 0.5 }.count }
    var firstEnginePoints: Double { games.reduce(0) { $0 + $1.firstEngineScore } }
    var secondEnginePoints: Double { Double(games.count) - firstEnginePoints }
}
