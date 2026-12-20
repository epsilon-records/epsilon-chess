import ChessCore
import Foundation
import Observation
import SwiftUI

enum BoardPerspective: String, CaseIterable, Identifiable {
    // Keep the existing storage value so older builds also open the same camera.
    case flat, cinematic

    var id: String { rawValue }
    var name: String { self == .flat ? "Classic 2D" : "3D" }

    static func load(from defaults: UserDefaults) -> Self {
        let value = defaults.string(forKey: "boardPerspective")
        if value == "isometric" {
            defaults.set(cinematic.rawValue, forKey: "boardPerspective")
            return .cinematic
        }
        return value.flatMap(Self.init(rawValue:)) ?? .flat
    }
}

/// How pieces are drawn. All styles are drawn in code; none copies an existing piece set.
enum PieceStyle: String, CaseIterable, Identifiable {
    case classic, diagram, epsilon, letters, tokens

    var id: String { rawValue }

    var name: String {
        switch self {
        case .classic: return "Classic"
        case .diagram: return "Diagram"
        case .epsilon: return "Epsilon"
        case .letters: return "Letters"
        case .tokens: return "Tokens"
        }
    }
}

/// Square colors for the board.
enum BoardTheme: String, CaseIterable, Identifiable {
    case green, wood, blue, slate, epsilon

    var id: String { rawValue }

    var name: String {
        switch self {
        case .green: return "Green"
        case .wood: return "Wood"
        case .blue: return "Blue"
        case .slate: return "Slate"
        case .epsilon: return "Epsilon"
        }
    }

    var light: Color {
        switch self {
        case .green: return Color(red: 0.93, green: 0.90, blue: 0.82)
        case .wood: return Color(red: 0.94, green: 0.85, blue: 0.71)
        case .blue: return Color(red: 0.87, green: 0.90, blue: 0.94)
        case .slate: return Color(red: 0.86, green: 0.86, blue: 0.86)
        case .epsilon: return Color(red: 1.00, green: 0.93, blue: 0.62)
        }
    }

    var dark: Color {
        switch self {
        case .green: return Color(red: 0.44, green: 0.56, blue: 0.48)
        case .wood: return Color(red: 0.71, green: 0.53, blue: 0.39)
        case .blue: return Color(red: 0.45, green: 0.56, blue: 0.69)
        case .slate: return Color(red: 0.50, green: 0.53, blue: 0.56)
        case .epsilon: return Color(red: 0.96, green: 0.66, blue: 0.13)
        }
    }
}

enum AppTheme: String, CaseIterable {
    case neobrutalism = "Neobrutalism"
    case classic = "Classic"
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var name: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum EngineChoice: String, CaseIterable, Identifiable, Codable, Sendable {
    case epsilon
    case external
    case neural

    var id: String { rawValue }
    var name: String {
        switch self {
        case .epsilon: "Epsilon Engine"
        case .external: "External UCI engine"
        case .neural: "Epsilon Neural v1 (experimental)"
        }
    }
}

/// The player's preferences, kept in UserDefaults.
enum AnalysisSensitivity: String, CaseIterable, Identifiable {
    case lenient, standard, strict
    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var thresholds: (inaccuracy: Double, mistake: Double, blunder: Double) {
        switch self {
        case .lenient: (0.40, 0.80, 2.00)
        case .standard: (0.25, 0.60, 1.50)
        case .strict: (0.15, 0.40, 1.00)
        }
    }
}


@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private let defaults: UserDefaults

    var appTheme: AppTheme { didSet { defaults.set(appTheme.rawValue, forKey: "appTheme") } }
    var usesInk: Bool {
        #if os(macOS)
        appTheme == .neobrutalism
        #else
        false
        #endif
    }

    var pieceStyle: PieceStyle { didSet { defaults.set(pieceStyle.rawValue, forKey: "pieceStyle") } }
    var boardTheme: BoardTheme { didSet { defaults.set(boardTheme.rawValue, forKey: "boardTheme") } }
    var boardPerspective: BoardPerspective { didSet { defaults.set(boardPerspective.rawValue, forKey: "boardPerspective") } }
    var appearanceMode: AppearanceMode { didSet { defaults.set(appearanceMode.rawValue, forKey: "appearanceMode") } }
    var showCoordinates: Bool { didSet { defaults.set(showCoordinates, forKey: "showCoordinates") } }
    var liveQuality: Bool { didSet { defaults.set(liveQuality, forKey: "liveQuality") } }
    var showLegalMoves: Bool { didSet { defaults.set(showLegalMoves, forKey: "showLegalMoves") } }
    var highlightLastMove: Bool { didSet { defaults.set(highlightLastMove, forKey: "highlightLastMove") } }
    var autoQueen: Bool { didSet { defaults.set(autoQueen, forKey: "autoQueen") } }
    var confirmResign: Bool { didSet { defaults.set(confirmResign, forKey: "confirmResign") } }
    var confirmMove: Bool { didSet { defaults.set(confirmMove, forKey: "confirmMove") } }
    /// Allow undo and redo of moves in casual games, timed or untimed. On by default.
    var allowTakebacks: Bool { didSet { defaults.set(allowTakebacks, forKey: "allowTakebacks") } }
    // Every game window must revoke its pending request before this setter returns.
    @ObservationIgnored private var drawCancellations: [UUID: () -> Void] = [:]
    var onlineDrawProbes: Bool {
        didSet {
            if !onlineDrawProbes {
                let pending = drawCancellations
                drawCancellations.removeAll()
                for cancel in pending.values { cancel() }
            }
            defaults.set(onlineDrawProbes, forKey: "onlineDrawProbes")
        }
    }

    func registerDrawProbe(_ id: UUID, cancel: @escaping () -> Void) {
        drawCancellations[id] = cancel
    }

    func removeDrawProbe(_ id: UUID) {
        drawCancellations[id] = nil
    }

    var enablePremoves: Bool { didSet { defaults.set(enablePremoves, forKey: "enablePremoves") } }
    var showExplanations: Bool { didSet { defaults.set(showExplanations, forKey: "showExplanations") } }
    var analysisSensitivity: AnalysisSensitivity { didSet { defaults.set(analysisSensitivity.rawValue, forKey: "analysisSensitivity") } }
    /// The computer plays known opening theory from its built-in book.
    var useOpeningBook: Bool { didSet { defaults.set(useOpeningBook, forKey: "useOpeningBook") } }
    /// Learn and reuse opening moves from games played locally on this device.
    var learnOpeningMoves: Bool { didSet { defaults.set(learnOpeningMoves, forKey: "learnOpeningMoves") } }
    /// Seconds the computer thinks per move in untimed games.
    var thinkingTime: Double { didSet { defaults.set(thinkingTime, forKey: "thinkingTime") } }
    var eloLimit: Int? { didSet { defaults.set(eloLimit, forKey: "epsilonElo") } }
    var playingStyle: EnginePlayingStyle { didSet { defaults.set(playingStyle.rawValue, forKey: "playingStyle") } }
    var engineChoice: EngineChoice { didSet { defaults.set(engineChoice.rawValue, forKey: "engineChoice") } }
    var externalEnginePath: String { didSet { defaults.set(externalEnginePath, forKey: "externalEnginePath") } }
    var multiPVLines: Int { didSet { defaults.set(multiPVLines, forKey: "multiPVLines") } }
    /// Time control for new games, as "minutes+increment", or "" for untimed.
    var timeControlCode: String { didSet { defaults.set(timeControlCode, forKey: "timeControl") } }
    /// Play subtle audio feedback for moves and important game events.
    var moveVolume: Double { didSet { defaults.set(moveVolume, forKey: "moveVolume") } }
    var soundsEnabled: Bool { didSet { defaults.set(soundsEnabled, forKey: "soundsEnabled") } }

    static let thinkingTimes: [Double] = [0.5, 1.5, 3, 5, 10]

    /// The app uses shared. Tests can reload standard defaults or supply an isolated suite.
    init(defaults d: UserDefaults = .standard) {
        defaults = d
        appTheme = AppTheme(rawValue: d.string(forKey: "appTheme") ?? "") ?? .neobrutalism
        pieceStyle = PieceStyle(rawValue: d.string(forKey: "pieceStyle") ?? "") ?? .classic
        boardTheme = BoardTheme(rawValue: d.string(forKey: "boardTheme") ?? "") ?? .green
        boardPerspective = .load(from: d)
        appearanceMode = AppearanceMode(rawValue: d.string(forKey: "appearanceMode") ?? "") ?? .system
        showCoordinates = d.object(forKey: "showCoordinates") as? Bool ?? true
        liveQuality = d.object(forKey: "liveQuality") as? Bool ?? true
        showLegalMoves = d.object(forKey: "showLegalMoves") as? Bool ?? true
        highlightLastMove = d.object(forKey: "highlightLastMove") as? Bool ?? true
        autoQueen = d.object(forKey: "autoQueen") as? Bool ?? false
        confirmResign = d.object(forKey: "confirmResign") as? Bool ?? true
        confirmMove = d.object(forKey: "confirmMove") as? Bool ?? false
        allowTakebacks = d.object(forKey: "allowTakebacks") as? Bool ?? true
        enablePremoves = d.object(forKey: "enablePremoves") as? Bool ?? true
        showExplanations = d.object(forKey: "showExplanations") as? Bool ?? true
        analysisSensitivity = AnalysisSensitivity(rawValue: d.string(forKey: "analysisSensitivity") ?? "") ?? .standard
        useOpeningBook = d.object(forKey: "useOpeningBook") as? Bool ?? true
        onlineDrawProbes = d.bool(forKey: "onlineDrawProbes")
        learnOpeningMoves = d.object(forKey: "learnOpeningMoves") as? Bool ?? false
        thinkingTime = d.object(forKey: "thinkingTime") as? Double ?? 1.5
        eloLimit = (d.object(forKey: "epsilonElo") as? Int).flatMap { (1000...2400).contains($0) ? $0 : nil }
        playingStyle = EnginePlayingStyle(rawValue: d.object(forKey: "playingStyle") as? Int ?? 0) ?? .balanced
        engineChoice = EngineChoice(rawValue: d.string(forKey: "engineChoice") ?? "") ?? .epsilon
        externalEnginePath = d.string(forKey: "externalEnginePath") ?? ""
        multiPVLines = min(5, max(1, d.object(forKey: "multiPVLines") as? Int ?? 3))
        timeControlCode = d.string(forKey: "timeControl") ?? ""
        let volume = d.object(forKey: "moveVolume") as? Double ?? 0.8
        moveVolume = volume.isFinite ? min(1, max(0, volume)) : 0.8
        soundsEnabled = d.object(forKey: "soundsEnabled") as? Bool ?? true
    }

    var timeControl: TimeControl? {
        get {
            let parts = timeControlCode.split(separator: "+").compactMap { Double($0) }
            return parts.count == 2 ? TimeControl(minutes: parts[0], increment: parts[1]) : nil
        }
        set { timeControlCode = newValue.map { "\($0.minutes)+\($0.increment)" } ?? "" }
    }

    /// Search limits for untimed games: deeper caps for longer thinking times.
    var untimedLimits: SearchLimits {
        SearchLimits(maxDepth: thinkingTime >= 3 ? 12 : 8, timeLimit: thinkingTime, useBook: useOpeningBook, playingStyle: playingStyle, eloLimit: eloLimit)
    }

    func restoreDefaults() {
        #if os(macOS)
        defaults.removeObject(forKey: "commentaryFrequency")
        defaults.removeObject(forKey: "automaticCommentary")
        defaults.removeObject(forKey: "gameAudio.v1")
        if defaults === UserDefaults.standard { GameAudio.shared.preferences = GameAudioPreferences() }
        #endif
        for key in ["appTheme", "liveQuality", "pieceStyle", "boardTheme", "boardPerspective", "appearanceMode", "showCoordinates", "showLegalMoves", "highlightLastMove",
                    "autoQueen", "confirmResign", "confirmMove", "allowTakebacks", "enablePremoves", "onlineDrawProbes", "showExplanations", "analysisSensitivity", "useOpeningBook", "learnOpeningMoves", "thinkingTime", "playingStyle", "engineChoice", "externalEnginePath", "multiPVLines", "timeControl", "soundsEnabled"] {
            defaults.removeObject(forKey: key)
        }
        pieceStyle = .classic
        boardTheme = .green
        boardPerspective = .flat
        appTheme = .neobrutalism
        appearanceMode = .system
        showCoordinates = true
        liveQuality = true
        showLegalMoves = true
        highlightLastMove = true
        autoQueen = false
        confirmResign = true
        confirmMove = false
        allowTakebacks = true
        enablePremoves = true
        showExplanations = true
        analysisSensitivity = .standard
        useOpeningBook = true
        onlineDrawProbes = false
        learnOpeningMoves = false
        thinkingTime = 1.5
        playingStyle = .balanced
        eloLimit = nil
        engineChoice = .epsilon
        externalEnginePath = ""
        multiPVLines = 3
        timeControlCode = ""
        soundsEnabled = true
        moveVolume = 0.8
    }
}

/// Device-local persistence for the optional learned opening book.
@MainActor
@Observable
final class LearnedOpeningBookStore {
    static let shared = LearnedOpeningBookStore()
    private(set) var book: LearnedOpeningBook

    private init() {
        if let data = UserDefaults.standard.data(forKey: "learnedOpeningBook.v1"),
           let decoded = try? JSONDecoder().decode(LearnedOpeningBook.self, from: data) {
            book = decoded
        } else {
            book = LearnedOpeningBook()
        }
    }

    var learnedPositionCount: Int { book.learnedPositionCount }
    var learnedMoveCount: Int { book.learnedMoveCount }

    func record(position: Position, move: Move) {
        book.record(position: position, move: move)
        persist()
    }

    func bestMove(in position: Position) -> Move? {
        book.bestMove(in: position)
    }

    func reset() {
        book.reset()
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(book) else { return }
        UserDefaults.standard.set(data, forKey: "learnedOpeningBook.v1")
    }
}
