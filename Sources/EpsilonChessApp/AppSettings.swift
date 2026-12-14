import ChessCore
import Foundation
import Observation
import SwiftUI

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

/// The player's preferences, kept in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    var pieceStyle: PieceStyle { didSet { defaults.set(pieceStyle.rawValue, forKey: "pieceStyle") } }
    var boardTheme: BoardTheme { didSet { defaults.set(boardTheme.rawValue, forKey: "boardTheme") } }
    var showCoordinates: Bool { didSet { defaults.set(showCoordinates, forKey: "showCoordinates") } }
    var showLegalMoves: Bool { didSet { defaults.set(showLegalMoves, forKey: "showLegalMoves") } }
    var highlightLastMove: Bool { didSet { defaults.set(highlightLastMove, forKey: "highlightLastMove") } }
    var autoQueen: Bool { didSet { defaults.set(autoQueen, forKey: "autoQueen") } }
    var confirmResign: Bool { didSet { defaults.set(confirmResign, forKey: "confirmResign") } }
    var showExplanations: Bool { didSet { defaults.set(showExplanations, forKey: "showExplanations") } }
    /// The computer plays known opening theory from its book.
    var useOpeningBook: Bool { didSet { defaults.set(useOpeningBook, forKey: "useOpeningBook") } }
    /// Seconds the computer thinks per move in untimed games.
    var thinkingTime: Double { didSet { defaults.set(thinkingTime, forKey: "thinkingTime") } }
    /// Time control for new games, as "minutes+increment", or "" for untimed.
    var timeControlCode: String { didSet { defaults.set(timeControlCode, forKey: "timeControl") } }

    static let thinkingTimes: [Double] = [0.5, 1.5, 3, 5, 10]

    private init() {
        let d = UserDefaults.standard
        pieceStyle = PieceStyle(rawValue: d.string(forKey: "pieceStyle") ?? "") ?? .classic
        boardTheme = BoardTheme(rawValue: d.string(forKey: "boardTheme") ?? "") ?? .green
        showCoordinates = d.object(forKey: "showCoordinates") as? Bool ?? true
        showLegalMoves = d.object(forKey: "showLegalMoves") as? Bool ?? true
        highlightLastMove = d.object(forKey: "highlightLastMove") as? Bool ?? true
        autoQueen = d.object(forKey: "autoQueen") as? Bool ?? false
        confirmResign = d.object(forKey: "confirmResign") as? Bool ?? true
        showExplanations = d.object(forKey: "showExplanations") as? Bool ?? true
        useOpeningBook = d.object(forKey: "useOpeningBook") as? Bool ?? true
        thinkingTime = d.object(forKey: "thinkingTime") as? Double ?? 1.5
        timeControlCode = d.string(forKey: "timeControl") ?? ""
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
        SearchLimits(maxDepth: thinkingTime >= 3 ? 12 : 8, timeLimit: thinkingTime, useBook: useOpeningBook)
    }

    func restoreDefaults() {
        for key in ["pieceStyle", "boardTheme", "showCoordinates", "showLegalMoves", "highlightLastMove",
                    "autoQueen", "confirmResign", "showExplanations", "useOpeningBook", "thinkingTime", "timeControl"] {
            defaults.removeObject(forKey: key)
        }
        pieceStyle = .classic
        boardTheme = .green
        showCoordinates = true
        showLegalMoves = true
        highlightLastMove = true
        autoQueen = false
        confirmResign = true
        showExplanations = true
        useOpeningBook = true
        thinkingTime = 1.5
        timeControlCode = ""
    }
}
