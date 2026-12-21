import EpsilonEngineFFI
import Foundation

// The app's view of the Rust engine (engine/, linked as EpsilonEngine.xcframework). The rules,
// the procedure, the search and the game record all run in Rust; these types only carry
// what the interface shows.

// MARK: JSON from the engine

private struct StateJSON: Decodable {
    struct PieceJSON: Decodable {
        let color: String
        let kind: String
    }
    struct MoveJSON: Decodable {
        let uci: String
        let san: String
        let from: Int
        let to: Int
        let promotion: String?
        let castle: Bool?
        let enPassant: Bool?
    }
    struct ResultJSON: Decodable {
        let kind: String
        let winner: String?
        let text: String
    }
    let fen: String
    let side: String
    let inCheck: Bool
    let fullmove: Int
    let halfmove: Int
    let board: [PieceJSON?]
    let legal: [MoveJSON]
    let history: [MoveJSON]
    let result: ResultJSON?
    let drawClaims: [DrawClaim]
    let adjudicated: Bool
    let position: String
    let positionExplanation: String?
    let reading: PositionReading?
    let opening: OpeningJSON?
    struct OpeningJSON: Decodable {
        let eco: String
        let name: String
    }
}

private struct DecisionJSON: Decodable {
    struct NoteJSON: Decodable {
        let step: Int
        let text: String
        let decisive: Bool
    }
    let uci: String
    let san: String
    let source: String
    let label: String
    let summary: String
    let notes: [NoteJSON]
    let line: String
    let evaluation: String?
}

/// Takes ownership of a string the engine returned.
private func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
    guard let pointer else { return nil }
    defer { ec_string_free(pointer) }
    return String(cString: pointer)
}

private func decode<T: Decodable>(_ type: T.Type, _ text: String?) -> T? {
    guard let data = text?.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
}

private extension StateJSON.MoveJSON {
    var move: Move {
        Move(from: from, to: to, promotion: promotion.flatMap(PieceKind.init(key:)),
             isCastle: castle ?? false, isEnPassant: enPassant ?? false)
    }
}

/// A move as the engine wrote it in UCI notation, for example "e7e8q".
private func move(uci: String) -> Move? {
    let chars = Array(uci)
    guard chars.count >= 4, let from = Sq.parse(String(chars[0...1])), let to = Sq.parse(String(chars[2...3])) else { return nil }
    let promotion: PieceKind? = chars.count > 4 ? PieceKind.allCases.first { $0.fenLetter == chars[4] } : nil
    return Move(from: from, to: to, promotion: promotion)
}

// MARK: Position

/// White-relative centipawns before tempo and draw scaling, plus static board evidence.
public struct PositionReading: Decodable, Sendable {
    public let position, material: Int
    public let whiteMinorPlan, blackMinorPlan: String?
    public let whiteStrength, blackStrength, whiteTarget, blackTarget: String?
}


/// A position as the engine sees it, with its legal moves and their algebraic notation.
public struct Position: Sendable {
    public let reading: PositionReading?
    public let fen: String
    /// Static Procedure context for this board. Absent for finished games.
    public let positionExplanation: String?
    public let board: [Piece?]
    public let sideToMove: PieceColor
    public let isInCheck: Bool
    /// Finished games suppress legal moves even when the king can escape.
    public let isCheckmate: Bool
    public let fullmoveNumber: Int
    public let halfmoveClock: Int
    /// The game so far as a UCI position command body ("fen … moves …"), so the engine
    /// sees repetitions.
    public let command: String
    private let legal: [(move: Move, san: String)]

    fileprivate init(_ s: StateJSON) {
        fen = s.fen
        positionExplanation = s.positionExplanation
        reading = s.reading
        board = s.board.map { p in
            p.flatMap { j in
                guard let kind = PieceKind(key: j.kind), let color = PieceColor(key: j.color) else { return nil }
                return Piece(kind, color)
            }
        }
        sideToMove = PieceColor(key: s.side) ?? .white
        isInCheck = s.inCheck
        isCheckmate = s.result?.kind == "checkmate"
        fullmoveNumber = s.fullmove
        halfmoveClock = s.halfmove
        command = s.position
        legal = s.legal.map { ($0.move, $0.san) }
    }

    public static let startFEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    public static let start = Position(fen: startFEN)!

    /// A position from FEN; nil if the engine rejects it.
    public init?(fen: String) {
        guard let game = GameHandle(fen: fen), let state = game.state else { return nil }
        self.init(state)
    }

    /// Legal moves; empty once the game is over.
    public func legalMoves() -> [Move] { legal.map(\.move) }
    public var hasLegalMove: Bool { !legal.isEmpty }

    /// Standard algebraic notation for one of this position's legal moves.
    public func san(_ m: Move) -> String {
        legal.first { $0.move == m }?.san ?? m.uci
    }

    public func kingSquare(of color: PieceColor) -> Int? {
        board.firstIndex(of: Piece(.king, color))
    }
}

extension Position: Equatable {
    public static func == (a: Position, b: Position) -> Bool {
        a.command == b.command && a.fen == b.fen
    }
}

// MARK: Game

/// A validated claim for the player to move. A nil UCI means claim now.
public struct DrawClaim: Decodable, Hashable, Sendable {
    public let uci: String?
    public let reason: String

    var pgnValue: String { uci ?? "current" }
}

public struct GameResult: Equatable, Sendable {
    /// The engine's name for how the game ended, such as "checkmate" or "timeForfeit".
    public let kind: String
    public let winner: PieceColor?
    public let description: String
}

private final class GameHandle: @unchecked Sendable {
    let pointer: OpaquePointer

    init?(fen: String) {
        guard let p = ec_game_new(fen) else { return nil }
        pointer = p
    }

    deinit { ec_game_free(pointer) }

    fileprivate var state: StateJSON? { decode(StateJSON.self, take(ec_game_state(pointer))) }
}

/// A game from its starting position. Every rule, including repetitions and how a game ends,
/// is decided by the engine.
public struct GameRecord: Sendable {
    private let handle: GameHandle
    /// The exact FEN position from which this record began (standard or custom).
    public let start: Position
    public private(set) var current: Position
    public private(set) var moves: [Move] = []
    // One entry per committed ply. Missing material in a custom start is never a capture.
    private var captures: [Piece?] = []

    public func captured(by side: PieceColor, through ply: Int) -> [Piece] {
        captures.prefix(max(0, ply)).compactMap { piece in
            guard let piece, piece.color != side else { return nil }
            return piece
        }
    }

    public private(set) var sanMoves: [String] = []
    public private(set) var result: GameResult?
    public private(set) var drawClaims: [DrawClaim] = []
    public private(set) var acceptedClaim: DrawClaim?
    /// A result decided off the board, including a successful draw claim.
    public private(set) var adjudication: GameResult?
    /// The most specific named opening the game has reached, such as "C50 Italian Game".
    public private(set) var opening: Opening?

    // Only validated main-line comments and annotation glyphs, indexed by ply.
    public internal(set) var pgnAnnotations: [Int: [String]] = [:]

    /// Attach saved comments and numeric glyphs only after the native replay.
    /// Invalid metadata must never inject movetext or invalidate a saved game.
    public mutating func restorePGNAnnotations(_ saved: [Int: [String]]) {
        for (ply, tokens) in saved where (0...moves.count).contains(ply) {
            let valid = tokens.filter { token in
                if token.first == "$" {
                    guard ply > 0, let value = UInt8(token.dropFirst()) else { return false }
                    return token == "$\(value)"
                }
                return token.first == "{" && token.last == "}" &&
                    !token.dropFirst().dropLast().contains(where: { $0 == "{" || $0 == "}" })
            }
            if !valid.isEmpty { pgnAnnotations[ply] = valid }
        }
    }

    public init(start: Position = .start) {
        handle = GameHandle(fen: start.fen) ?? GameHandle(fen: Position.startFEN)!
        self.start = start
        current = start
        refresh()
    }

    private mutating func refresh() {
        guard let s = handle.state else { return }
        current = Position(s)
        moves = s.history.compactMap { h in
            // The legal move as it was played, with its castling and en passant flags.
            Move(from: h.from, to: h.to, promotion: move(uci: h.uci)?.promotion)
        }
        sanMoves = s.history.map(\.san)
        result = s.result.map { GameResult(kind: $0.kind, winner: $0.winner.flatMap(PieceColor.init(key:)), description: $0.text) }
        adjudication = s.adjudicated ? result : nil
        drawClaims = s.drawClaims
        if !s.adjudicated { acceptedClaim = nil }
        opening = s.opening.map { Opening(eco: $0.eco, name: $0.name) }
    }

    /// Reconstruct a historical main-line position from the original start, preserving custom FEN.
    /// `ply` is the number of half-moves to replay; zero returns the starting position.
    public func position(atPly ply: Int) -> Position? {
        guard (0...moves.count).contains(ply) else { return nil }
        var replay = GameRecord(start: start)
        for recordedMove in moves.prefix(ply) {
            guard let legal = replay.current.legalMoves().first(where: { $0.uci == recordedMove.uci }),
                  replay.play(legal) else { return nil }
        }
        return replay.current
    }

    /// Creates an independent record replayed from the original start through `ply`.
    /// Unlike copying the value directly, this does not share the underlying engine handle.
    public func fork(atPly ply: Int) -> GameRecord? {
        guard (0...moves.count).contains(ply) else { return nil }
        var fork = GameRecord(start: start)
        for recordedMove in moves.prefix(ply) {
            guard let legal = fork.current.legalMoves().first(where: { $0.uci == recordedMove.uci }),
                  fork.play(legal) else { return nil }
        }
        return fork
    }

    /// Plays `m` if it is legal and the game is not over. Returns whether it was played.
    @discardableResult
    public mutating func play(_ m: Move) -> Bool {
        guard result == nil else { return false }
        let played = ec_game_play(handle.pointer, m.uci)
        if played {
            // Callers may supply UCI coordinates without the en passant flag.
            let diagonalPawn = current.board[m.from]?.kind == .pawn && m.from % 8 != m.to % 8
            let victim = current.board[m.to] ?? (diagonalPawn ? current.board[m.from / 8 * 8 + m.to % 8] : nil)
            captures.append(victim)
            refresh()
        }
        return played
    }

    public mutating func resign(_ color: PieceColor) {
        guard result == nil else { return }
        ec_game_resign(handle.pointer, UInt32(color.rawValue))
        refresh()
    }

    @discardableResult
    public mutating func claimDraw(_ claim: DrawClaim) -> Bool {
        guard drawClaims.contains(claim) else { return false }
        if let uci = claim.uci {
            guard ec_game_claim_draw(handle.pointer, uci) else { return false }
        } else {
            guard ec_game_claim_draw(handle.pointer, nil) else { return false }
        }
        acceptedClaim = claim
        refresh()
        return true
    }

    public mutating func agreeDraw() {
        guard result == nil else { return }
        ec_game_agree_draw(handle.pointer)
        refresh()
    }

    /// `color` ran out of time. It loses unless the opponent has no way to checkmate.
    public mutating func flagFell(_ color: PieceColor) {
        guard result == nil else { return }
        ec_game_flag(handle.pointer, UInt32(color.rawValue))
        refresh()
    }

    /// Takes back the last move, or first an off-board result.
    public mutating func undo() {
        ec_game_undo(handle.pointer)
        refresh()
        if captures.count > moves.count { captures.removeLast(captures.count - moves.count) }
        pgnAnnotations = pgnAnnotations.filter { $0.key <= moves.count }
    }

    mutating func recordScore(_ score: String) throws {
        guard ec_game_record_score(handle.pointer, score) else { throw PGNImportError.invalidHeader("Result") }
        refresh()
    }
}

// MARK: Procedure

/// The seven steps of "A Systematic Procedure for Move Selection in Chess".
public enum ProcedureStep: Int, CaseIterable, Sendable, Identifiable {
    case opponentThreat = 1
    case fork
    case pin
    case attack
    case defense
    case leastValuableUnit
    case verification

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .opponentThreat: return "Opponent's threat"
        case .fork: return "Fork"
        case .pin: return "Pin and skewer"
        case .attack: return "Attack"
        case .defense: return "Defense"
        case .leastValuableUnit: return "Least valuable unit"
        case .verification: return "Verification"
        }
    }
}

/// Which part of the procedure produced the chosen move.
public enum DecisionSource: String, Sendable, Equatable {
    case neural, checkmate, fork, pin, skewer, attack, check, tempo, defense, quiet, damageControl, stalemate, combination, book

    public var label: String {
        switch self {
        case .checkmate: return "Attack: checkmate"
        case .fork: return "Fork"
        case .pin: return "Pin"
        case .skewer: return "Skewer"
        case .attack: return "Attack"
        case .check: return "Check"
        case .tempo: return "Tempo"
        case .defense: return "Defense"
        case .neural: return "Neural search"
        case .quiet: return "Quiet move"
        case .damageControl: return "Damage control"
        case .stalemate: return "Draw by stalemate"
        case .combination: return "Combination"
        case .book: return "Opening book"
        }
    }
}

public struct StepNote: Sendable, Identifiable {
    public let step: ProcedureStep
    public let text: String
    /// True for the step that decided the move.
    public let decisive: Bool
    public var id: Int { step.rawValue }
}

public struct AnalysisVariation: Sendable, Identifiable {
    public let rank: Int
    public let evaluation: String?
    public let line: String
    public var id: Int { rank }
    public init(rank: Int, evaluation: String?, line: String) {
        self.rank = rank
        self.evaluation = evaluation
        self.line = line
    }
}

public struct Decision: Sendable {
    public let move: Move
    public let san: String
    public let source: DecisionSource
    public let summary: String
    public let notes: [StepNote]
    /// The line the search expects, in algebraic notation; empty when no search ran.
    public let line: String
    /// The search's evaluation for the mover, such as "+1.4" or "mate in 3"; nil when no search ran.
    public let evaluation: String?
    public let variations: [AnalysisVariation]

    public init(move: Move, san: String, source: DecisionSource, summary: String,
                notes: [StepNote], line: String, evaluation: String?, variations: [AnalysisVariation] = []) {
        self.move = move
        self.san = san
        self.source = source
        self.summary = summary
        self.notes = notes
        self.line = line
        self.evaluation = evaluation
        self.variations = variations
    }
}

/// A named opening from the Lichess opening database (CC0).
public struct Opening: Sendable, Equatable {
    public let eco: String
    public let name: String
}

/// Qualitative behavior presets for the built-in Epsilon Engine. They are not Elo ratings.
public enum EnginePlayingStyle: Int, CaseIterable, Identifiable, Sendable {
    case balanced = 0, tactical = 1, positional = 2, beginnerFriendly = 3
    public var id: Int { rawValue }
    public var name: String {
        switch self {
        case .balanced: "Balanced"
        case .tactical: "Tactical"
        case .positional: "Positional"
        case .beginnerFriendly: "Beginner-friendly"
        }
    }
    public var explanation: String {
        switch self {
        case .balanced: "Uses Epsilon Engine's normal search with no style bias."
        case .tactical: "Among close alternatives, favors forcing moves, checks, and tactical opportunities."
        case .positional: "Among close alternatives, favors quiet improvements and safer piece placement."
        case .beginnerFriendly: "Uses a deliberately reduced, repeatable search profile. It is not a calibrated rating."
        }
    }
}

public struct SearchLimits: Sendable {
    public var maxDepth: Int
    /// Play moves from the opening book while the position is in it.
    public var useBook: Bool
    /// Seconds; nil searches to `maxDepth` however long it takes.
    public var timeLimit: Double?
    public var mateSearchMoves: Int
    public var playingStyle: EnginePlayingStyle
    public var eloLimit: Int?

    public init(maxDepth: Int, timeLimit: Double?, mateSearchMoves: Int = 3, useBook: Bool = false,
                playingStyle: EnginePlayingStyle = .balanced, eloLimit: Int? = nil) {
        self.maxDepth = maxDepth
        self.useBook = useBook
        self.timeLimit = timeLimit
        self.mateSearchMoves = mateSearchMoves
        self.playingStyle = playingStyle
        self.eloLimit = eloLimit
    }

    /// For play: deepens until the time is used, up to 8 plies.
    public static let play = SearchLimits(maxDepth: 8, timeLimit: 1.5, useBook: true)
    /// A fixed depth, so results do not depend on machine speed.
    public static func fixed(depth: Int) -> SearchLimits { SearchLimits(maxDepth: depth, timeLimit: nil) }

    fileprivate var milliseconds: UInt32 { timeLimit.map { UInt32(max(1, $0 * 1000)) } ?? 0 }
}

/// Runs the procedure in the Rust engine: the opponent's threat first, then fork, pin, attack
/// and defense, executed with the least valuable unit and verified by look-ahead search.
public struct ProcedureEngine: Sendable {
    public let limits: SearchLimits

    public init(limits: SearchLimits = .play) {
        self.limits = limits
    }

    /// The move for the side to move, with the explanation; nil when there is no legal move.
    public func decide(_ p: Position) -> Decision? {
        let text = take(ec_decide_with_elo(p.command, UInt32(limits.maxDepth), limits.milliseconds,
                                             UInt32(limits.mateSearchMoves), limits.useBook,
                                             UInt32(limits.playingStyle.rawValue), UInt32(clamping: limits.eloLimit ?? 0)))
        guard let d = decode(DecisionJSON.self, text) else { return nil }
        let played = p.legalMoves().first { $0.uci == d.uci } ?? move(uci: d.uci)
        guard let played else { return nil }
        return Decision(
            move: played,
            san: d.san,
            source: DecisionSource(rawValue: d.source) ?? .quiet,
            summary: d.summary,
            notes: d.notes.compactMap { n in
                ProcedureStep(rawValue: n.step).map { StepNote(step: $0, text: n.text, decisive: n.decisive) }
            },
            line: d.line,
            evaluation: d.evaluation
        )
    }

    /// Whether the engine, playing `color`, accepts a draw offered in `p`: when it stands half a
    /// pawn or more worse, or when level after move 30.
    public func acceptsDraw(in p: Position, as color: PieceColor, depth: Int = 5) -> Bool {
        ec_accepts_draw(p.command, UInt32(color.rawValue), UInt32(depth), limits.milliseconds)
    }
}

/// The engine library's version.
public var engineVersion: String { String(cString: ec_version()) }

/// Serialize badge work across windows, independently of playing engines.
public actor MoveQualityAnalyzer {
    public static let shared = MoveQualityAnalyzer()

    public func evaluate(_ position: Position, move: Move) -> MoveQuality? {
        guard !Task.isCancelled else { return nil }
        return decode(MoveQuality.self, take(ec_move_quality(position.command, move.uci)))
    }
}
