import ChessCore
import Foundation
import Observation

/// Versioned snapshot of the active game used for launch-time restoration.
private struct SavedGame: Codable {
    let version: Int
    let humanColor: Int
    let moves: [String]
    let timeControlMinutes: Double?
    let timeControlIncrement: Double?
    let clocks: [Int: ClockReading]?
    let whiteSeconds: Double?
    let blackSeconds: Double?
    let startFEN: String?
    let isLocalTwoPlayer: Bool?
    let pgnAnnotations: [Int: [String]]?
    var eventID: UUID?
    var eventHeaders: [String: String]?
}

struct BoardAnnotationArrow: Codable, Equatable, Sendable {
    let from: Int
    let to: Int
}

private struct BoardPositionAnnotation: Codable, Equatable, Sendable {
    var squares: Set<Int> = []
    var arrows: [BoardAnnotationArrow] = []
    var note: String = ""
}

struct EvaluationPoint: Identifiable, Sendable {
    let ply: Int
    let whiteScore: Double
    var id: Int { ply }
}

struct MoveAnalysis: Identifiable, Sendable {
    let ply: Int
    let san: String
    let evaluation: String?
    let bestMove: String?
    let classification: String
    let pawnLoss: Double?
    let lesson: String?
    var id: Int { ply }

    static func rows(game: GameRecord, decisions: [Decision?], sensitivity: AnalysisSensitivity) -> [MoveAnalysis] {
        guard decisions.count == game.moves.count + 1 else { return [] }
        let thresholds = sensitivity.thresholds
        return game.moves.indices.map { index in
            let choice = decisions[index]
            let loss: Double?
            let classification: String
            if let before = numericEvaluation(choice?.evaluation),
                let after = numericEvaluation(decisions[index + 1]?.evaluation)
            {
                // The next score is opponent-relative. Compare at centipawn precision
                // so e.g. 0.7 - 0.1 lands exactly on the standard mistake boundary.
                // Searching one ply deeper can change the score even for the top pick.
                let playedBest = choice?.move.uci == game.moves[index].uci
                let drop = playedBest ? 0 : max(0, (before * 100).rounded() + (after * 100).rounded()) / 100
                loss = drop
                if drop >= thresholds.blunder {
                    classification = "Blunder"
                } else if drop >= thresholds.mistake {
                    classification = "Mistake"
                } else if drop >= thresholds.inaccuracy {
                    classification = "Inaccuracy"
                } else {
                    classification = "Best"
                }
            } else {
                loss = nil
                classification = "Unrated"
            }
            return MoveAnalysis(
                ply: index + 1, san: game.sanMoves[index], evaluation: choice?.evaluation,
                bestMove: choice?.san, classification: classification, pawnLoss: loss,
                lesson: choice?.notes.first(where: { $0.decisive })?.text)
        }
    }

    static func numericEvaluation(_ text: String?) -> Double? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.localizedCaseInsensitiveContains("mate") else { return nil }
        guard let value = Double(trimmed), value.isFinite else { return nil }
        return value
    }
}

@MainActor
@Observable
final class GameModel {
    #if os(macOS)
    let tournament = EngineTournamentController()
    private let matchActivity = MatchActivity()

    var matchMenuStatus: String? {
        guard isEngineMatchRunning, let settings = activeEngineMatchSettings else { return nil }
        return isBetweenMatchGames
            ? "Game \(engineMatchProgress) of \(settings.games) finished · Paused"
            : "Playing game \(engineMatchProgress + 1) of \(settings.games)"
    }

    func prepareForApplicationQuit() {
        // Stop workers without turning a quit into a match result or a local takeback.
        thinkingID += 1
        engineCancellation?.cancel()
        clockTask?.cancel()
        matchActivity.setActive(false)
        tournament.stop()
    }

    let commentary = Commentary()
    let gm = GMChat()
    var permitsGM: Bool { !competitive && !isEngineMatchRunning }
    var permitsCommentary: Bool {
        !competitive && !isLocalTwoPlayer && !isReviewing
    }
    #endif

    private(set) var record = GameRecord() {
        didSet {
            // Any other change to the game starts a new line. Redo belongs to the old one.
            takebacks.undone = []
            #if os(macOS)
            gm.positionChanged(in: self)
            #endif
            // Includes undo, replay to the same FEN, replacement and adjudication.
            clearDrawOffers()
        }
    }
    private var eventID = UUID()
    private var matchHeaders: [String: String] = [:]
    /// The import already had its result, so importing it again is the same event.
    private var importedFinished = false
    private var explorerRoot: GameRecord?
    private var explorerStartFEN = Position.startFEN
    private var explorerPrefixMoves: [String] = []
    private(set) var explorerRecord: GameRecord?
    private(set) var reviewPly: Int?
    private var reviewedPosition: Position? {
        didSet {
            #if os(macOS)
            gm.positionChanged(in: self)
            #endif
        }
    }
    private var reviewedLastMove: Move?
    private(set) var humanColor: PieceColor = .white
    private(set) var isLocalTwoPlayer = false
    /// The side whose clock expired in this session; nil for other game endings.
    private(set) var flaggedColor: PieceColor?
    var flipped = false
    var reasoningSide: PieceColor {
        if boardHoldsMatchGame {
            return matchBoardEpsilonSide ?? lastChoice?.mover ?? position.sideToMove
        }
        return isLocalTwoPlayer ? position.sideToMove : humanColor.opposite
    }
    var selected: Int?
    private(set) var pendingMove: Move?
    private(set) var premoves: [Move] = []
    var premove: Move? { premoves.first }
    static let premoveLimit = 5

    // Project only our own queued actions for input. The real board and move
    // history never change until a reply makes the first move legal.
    var premoveBoard: [Piece?] {
        var board = position.board
        for move in premoves {
            guard let piece = board[move.from] else { continue }
            board[move.from] = nil
            let promotes = piece.kind == .pawn && [0, 7].contains(Sq.rank(move.to))
            board[move.to] = promotes ? Piece(move.promotion ?? .queen, humanColor) : piece
            if piece.kind == .king, Sq.file(move.from) == 4,
                Sq.rank(move.from) == Sq.rank(move.to), abs(move.to - move.from) == 2
            {
                let rook = move.from + (move.to > move.from ? 3 : -4)
                if board[rook] == Piece(.rook, humanColor) {
                    board[(move.from + move.to) / 2] = board[rook]
                    board[rook] = nil
                }
            }
        }
        return board
    }
    /// Each presentation has a distinct identity, even after resetting to the same position.
    struct Promotion: Identifiable {
        static let kinds: [PieceKind] = [.queen, .rook, .bishop, .knight]
        let id = UUID()
        let from: Int
        let to: Int
        let color: PieceColor
        let isPremove: Bool
    }
    private(set) var promotionChoices: Promotion?
    /// The engine's explanation of its last move.
    private var recordedChoice: RecordedChoice?
    var lastChoice: RecordedChoice? {
        guard !isReviewing, !competitive || result != nil else { return nil }
        return recordedChoice
    }
    var lastDecision: Decision? { lastChoice?.decision }
    /// The procedure run for the player's side, on request.
    private(set) var hint: Decision?
    private(set) var isThinking = false
    /// The engine's answer to the player's last draw offer, shown until the next move.
    private(set) var drawOfferReply: String?
    /// The move count at the player's last draw offer: one offer per move.
    private var drawOfferedAt: Int?
    private var activeDrawOffer: UUID?
    private(set) var epsilonOffer: UUID?
    private var offeredThisGame = false
    var isConsideringDraw: Bool { activeDrawOffer != nil }
    private(set) var storageError: String?
    /// False once the latest state of this game could not be stored, such as
    /// a finished game while saving is paused.
    private(set) var isCurrentGameSaved = true
    private(set) var archivedGames: [ArchivedGame] = []
    private(set) var preferredEngineMatchSettings = EngineMatchSettings.defaults()
    private(set) var engineMatchReports: [EngineMatchReport] = []
    private(set) var latestEngineMatchReport: EngineMatchReport?
    private(set) var isEngineMatchRunning = false {
        didSet {
            #if os(macOS)
            matchActivity.setActive(isEngineMatchRunning && !isBetweenMatchGames)
            #endif
        }
    }
    private(set) var engineMatchProgress = 0
    private(set) var isBetweenMatchGames = false {
        didSet {
            #if os(macOS)
            matchActivity.setActive(isEngineMatchRunning && !isBetweenMatchGames)
            #endif
        }
    }
    private(set) var engineMatchError: String?
    private var activeEngineMatchSettings: EngineMatchSettings?
    private var engineMatchGames: [EngineMatchGameReport] = []
    private var matchGameID = UUID().uuidString
    /// `gameID` when a match put its game on the board. Every replacement changes `gameID`.
    private var matchBoardID: Int?
    // Keep the side with the board after match progress advances and settings clear.
    private var matchBoardEpsilonSide: PieceColor?
    /// Remains true for a finished match game awaiting a late save. Explicit
    /// Stop Match changes gameID when it returns to local play.
    private var boardHoldsMatchGame: Bool { matchBoardID == gameID }
    private(set) var lessons = SelfPlayLessons.load() {
        didSet {
            do { try lessons.save() } catch { storageError = "Could not save self-play lessons." }
        }
    }

    func enableLessons(_ enabled: Bool) { lessons.enabled = enabled }
    func resetLessons() { lessons = SelfPlayLessons(enabled: lessons.enabled) }

    private var learnsFromMatch: Bool {
        !competitive && isEngineMatchRunning && activeEngineMatchSettings?.isSelfPlay == true && lessons.enabled
    }

    var matchBookWarning: Move? {
        guard learnsFromMatch, activeEngineMatchSettings?.useOpeningBook == true else { return nil }
        return lessons.reconsider(in: record)
    }

    private var engineMatchStartedAt: Date?
    private var engineCancellation: EngineCancellationToken?
    #if DEBUG && os(macOS)
    var runningEngineProcess: Process? { engineCancellation?.runningProcess }
    #endif
    private(set) var annotationSquares: Set<Int> = []
    private(set) var annotationArrows: [BoardAnnotationArrow] = []
    private(set) var annotationNote = ""
    private var annotationsByPosition: [String: BoardPositionAnnotation] = [:]
    /// Only marks can be undone, within this game and position.
    private var annotationUndo: [String: [(squares: Set<Int>, arrows: [BoardAnnotationArrow])]] = [:]
    private(set) var canUndoAnnotation = false
    // MARK: Post-game / position analysis
    private(set) var moveAnalysis: [MoveAnalysis] = []
    private(set) var estimatedAccuracy: Int?
    private(set) var playerAccuracy: [PieceColor: Int] = [:]
    private(set) var evaluationGraph: [EvaluationPoint] = []
    private(set) var analysisProgress = 0
    private(set) var analysisTotal = 0
    private(set) var isAnalyzing = false
    private(set) var analysisError: String?
    private var analysisRunID = 0

    // MARK: Clocks
    /// The time control for the next new game; nil plays without clocks. Kept in Settings.
    var preferredTimeControl: TimeControl? {
        get { settings.timeControl }
        set { settings.timeControl = newValue }
    }
    private let settings = AppSettings.shared
    /// The current game's time control; nil when untimed.
    private(set) var timeControl: TimeControl?
    /// Seconds left for each side at the start of the current turn.
    private var takebacks = TakebackHistory()
    private var remaining: [PieceColor: Double] = [:]
    /// When the side to move's clock started running; nil while clocks are stopped.
    private var turnStart: Date?
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    /// Refreshed by the clock task so the clock display updates.
    private(set) var now = Date()

    /// The engine for untimed games, using the thinking time from Settings.
    private var engine: AppChessEngine {
        AppChessEngine(
            limits: settings.untimedLimits, choice: settings.engineChoice, executablePath: settings.externalEnginePath,
            multiPV: settings.multiPVLines)
    }
    private var thinkingID = 0
    private(set) var boardMotion: BoardMotion?
    /// Changes on every new game, so results computed for an earlier game are dropped.
    private(set) var gameID = 0 {
        didSet {
            annotationUndo.removeAll()
            canUndoAnnotation = false
            activeDrawOffer = nil
            takebacks = TakebackHistory()
            rewindQuality(to: 0)
            #if os(macOS)
            commentary.resetGame()
            gm.reset()
            reactionAudio.stopReactions()
            reactions = ReactionHistory()
            #endif
            boardMotion = nil
            clearDrawOffers()
            offeredThisGame = false
        }
    }
    #if os(macOS)
    @ObservationIgnored private var reactions = ReactionHistory()
    @ObservationIgnored var reactionAudio = GameAudio.shared
    #endif
    private var qualityHistory = QualityHistory()
    @ObservationIgnored private var qualityTasks: [Int: Task<Void, Never>] = [:]

    // GameModel runs local games only. Online sessions must supply competitive
    // context before requesting or displaying any analysis.
    private var permitsQuality: Bool {
        QualityHistory.permitted(
            enabled: settings.liveQuality, competitive: competitive,
            postGameReview: isReviewing && result != nil)
    }

    var qualities: [Int: MoveQuality] { permitsQuality ? qualityHistory.results : [:] }
    var displayedQuality: MoveQuality? { qualities[reviewPly ?? record.moves.count] }

    private func rewindQuality(to ply: Int) {
        #if os(macOS)
        commentary.rewind(to: ply)
        reactions.cancel()
        #endif
        for key in qualityTasks.keys.filter({ $0 > ply }) {
            qualityTasks.removeValue(forKey: key)?.cancel()
        }
        qualityHistory.rewind(to: ply)
    }

    func qualityPreferenceChanged() {
        if settings.liveQuality {
            requestDisplayedQuality()
        } else {
            for task in qualityTasks.values { task.cancel() }
            qualityTasks.removeAll()
            qualityHistory.cancelPending()
            #if os(macOS)
            reactions.cancel()
            #endif
        }
    }

    func requestDisplayedQuality() {
        let ply = reviewPly ?? record.moves.count
        guard ply > 0, permitsQuality, qualities[ply] == nil, qualityTasks[ply] == nil,
            let before = record.position(atPly: ply - 1)
        else { return }
        requestQuality(before: before, move: record.moves[ply - 1], ply: ply)
    }

    private func requestQuality(before: Position, move: Move, ply: Int, speaker: MoveSpeaker? = nil) {
        #if os(macOS)
        // Remember the attempt even when evaluations are disabled or later cancelled.
        let reaction =
            speaker != nil ? reactions.commit(position: before.fen, move: move.uci, eligible: permitsQuality) : nil
        let broadcast = speaker != nil && permitsCommentary && commentary.enabled && !record.current.isCheckmate
        let generation = commentary.generation
        #else
        let broadcast = false
        #endif
        guard permitsQuality || broadcast, qualities[ply] == nil, qualityTasks[ply] == nil else { return }
        let ticket = qualityHistory.begin(ply)
        qualityTasks[ply] = Task(priority: .utility) { [weak self] in
            let quality = await MoveQualityAnalyzer.shared.evaluate(before, move: move)
            guard let self, !Task.isCancelled else { return }
            self.qualityTasks[ply] = nil
            self.qualityHistory.finish(self.permitsQuality ? quality : nil, ply: ply, ticket: ticket)
            #if os(macOS)
            if broadcast, let speaker, self.permitsCommentary, self.commentary.generation == generation {
                self.commentary.call(before: before, move: move, speaker: speaker, quality: quality, ply: ply)
            }
            if let reaction,
                let track = self.reactions.consume(
                    ticket: reaction, classification: self.qualities[ply]?.label ?? "Unrated",
                    competitive: self.competitive, reviewing: self.isReviewing)
            {
                self.reactionAudio.react(track)
            }
            #endif
        }
    }

    func loadPosition(fen: String) -> Bool {
        guard let start = Position(fen: fen) else { return false }
        loadPosition(start)
        return true
    }

    #if os(macOS)
    struct EditorSession: Identifiable {
        let id: Int
        let position: Position
        let live: Position
        let result: GameResult?
        let deadline: Date?
    }

    var canCompareEngines: Bool {
        canPractice && position.hasLegalMove
    }

    var canPractice: Bool {
        editorSession != nil && (timeControl == nil || result != nil)
    }

    var editorSession: EditorSession? {
        guard !competitive, !isEngineMatchRunning, !isThinking, !isConsideringDraw,
            !isAnalyzing, promotionChoices == nil, pendingMove == nil, premove == nil
        else { return nil }
        return EditorSession(
            id: gameID, position: position, live: record.current,
            result: result, deadline: clockDeadline)
    }

    func canContinueEditing(_ session: EditorSession) -> Bool {
        guard let current = editorSession else { return false }
        return session.id == current.id && session.live == current.live && session.position == current.position
            && session.result == current.result && session.deadline == current.deadline
    }

    func playDraft(
        _ draft: PositionDraft, session: EditorSession, confirmed: Bool,
        at confirmation: Date = Date()
    ) -> Bool {
        // A confirmation can arrive between display ticks. Never apply the
        // old deadline to a replacement game, even at the same position.
        guard confirmed, canContinueEditing(session), !adjudicateExpiry(at: confirmation),
            case let .success(start) = draft.validate(), start.hasLegalMove
        else { return false }
        loadPosition(start)
        return true
    }
    #endif

    let storage: GameStorage
    private let competitive: Bool
    private let matchDefaults: UserDefaults

    /// Open an explicit record without restoring a different saved session.
    init(competitive: Bool, record: GameRecord, defaults: UserDefaults = .standard) {
        self.competitive = competitive
        matchDefaults = defaults
        storage = GameStorage(defaults)
        self.record = record
        validateStorage()
    }

    init(competitive: Bool, defaults: UserDefaults = .standard, recoveryURL: URL? = nil) {
        matchDefaults = defaults
        storage = GameStorage(defaults, recoveryURL: recoveryURL)
        self.competitive = competitive
        validateStorage()
        preferredEngineMatchSettings =
            Self.readEngineMatchSettings(defaults)
            ?? EngineMatchSettings.defaults(externalPath: settings.externalEnginePath)
        engineMatchReports = Self.readEngineMatchReports()
        latestEngineMatchReport = engineMatchReports.first
        if let data = UserDefaults.standard.data(forKey: "boardAnnotations.v1"),
            let saved = try? JSONDecoder().decode([String: BoardPositionAnnotation].self, from: data)
        {
            annotationsByPosition = saved
        }
        restoreSavedGame()
        loadPositionAnnotations()
    }

    /// In-memory games can supply replies without launching a search or saving a session.
    typealias ReplyHandler = @MainActor (Decision?) -> Void
    @ObservationIgnored private var requestReply: ((AppChessEngine, @escaping ReplyHandler) -> Void)?

    convenience init(
        competitive: Bool, record: GameRecord, human: PieceColor,
        requestReply: @escaping (@escaping ReplyHandler) -> Void
    ) {
        self.init(competitive: competitive, record: record, human: human) { _, finish in
            requestReply(finish)
        }
    }

    convenience init(
        competitive: Bool, record: GameRecord, human: PieceColor,
        defaults: UserDefaults = .standard,
        requestReply: @escaping (AppChessEngine, @escaping ReplyHandler) -> Void
    ) {
        self.init(competitive: competitive, record: record, defaults: defaults)
        self.humanColor = human
        self.requestReply = requestReply
        engineMoveIfNeeded()
    }

    private func validateStorage() {
        archivedGames = storage.loadLibrary()
        // A preferred active game must never hide an unreadable interrupted match.
        for slot in [GameStorage.Slot.active, .interrupted] {
            _ = storage.read(slot, decode: Self.decodeSnapshot)
        }
    }

    private static func readEngineMatchSettings(_ defaults: UserDefaults) -> EngineMatchSettings? {
        guard let data = defaults.data(forKey: "engineMatchSettings.v1") else { return nil }
        return try? JSONDecoder().decode(EngineMatchSettings.self, from: data)
    }

    private static func readEngineMatchReports() -> [EngineMatchReport] {
        guard let data = UserDefaults.standard.data(forKey: "engineMatchReports.v1"),
            let reports = try? JSONDecoder().decode([EngineMatchReport].self, from: data)
        else { return [] }
        return reports.sorted { $0.completedAt > $1.completedAt }
    }

    private func persistEngineMatchSettings() {
        guard let data = try? JSONEncoder().encode(preferredEngineMatchSettings) else { return }
        matchDefaults.set(data, forKey: "engineMatchSettings.v1")
    }

    private func persistEngineMatchReports() {
        guard let data = try? JSONEncoder().encode(engineMatchReports) else {
            storageError = "Engine match reports could not be saved."
            return
        }
        UserDefaults.standard.set(data, forKey: "engineMatchReports.v1")
    }

    /// Rebuild the saved game by replaying legal UCI moves through the Rust rules engine.
    private static func decodeSnapshot(_ data: Data) -> (SavedGame, GameRecord)? {
        guard let saved = try? JSONDecoder().decode(SavedGame.self, from: data),
            (saved.version == 1 || saved.version == 2),
            let start = Position(fen: saved.startFEN ?? Position.startFEN)
        else { return nil }
        var restored = GameRecord(start: start)
        for uci in saved.moves {
            guard let move = restored.current.legalMoves().first(where: { $0.uci == uci }),
                restored.play(move)
            else { return nil }
        }
        if let annotations = saved.pgnAnnotations { restored.restorePGNAnnotations(annotations) }
        return (saved, restored)
    }

    private func restoreSavedGame() {
        guard
            let (saved, restored) = storage.read(.active, decode: Self.decodeSnapshot)
                ?? storage.read(.interrupted, decode: Self.decodeSnapshot)
        else { return }
        eventID = saved.eventID ?? UUID()
        matchHeaders = saved.eventHeaders ?? [:]
        isCurrentGameSaved = true
        record = restored
        humanColor = PieceColor(rawValue: saved.humanColor) ?? .white
        isLocalTwoPlayer = saved.isLocalTwoPlayer ?? false
        if let minutes = saved.timeControlMinutes, let increment = saved.timeControlIncrement {
            timeControl = TimeControl(minutes: minutes, increment: increment)
            remaining = [
                .white: saved.whiteSeconds ?? minutes * 60,
                .black: saved.blackSeconds ?? minutes * 60,
            ]
            takebacks.clocks = saved.clocks ?? [:]
            if record.moves.count >= 2, result == nil {
                turnStart = Date()
                startClockTask()
            }
        }
        if result == nil { engineMoveIfNeeded() }
    }

    /// Save a compact, versioned snapshot. Clock time is charged up to the save instant.
    private func persistGame() {
        guard requestReply == nil else { return }
        isCurrentGameSaved = saveGame()
    }

    func continueWithoutRecovery() {
        storage.continueWithoutRecovery()
        if !isCurrentGameSaved { persistGame() }
    }

    private func saveGame() -> Bool {
        guard storage.canSave() else { return false }
        if boardHoldsMatchGame {
            if record.result != nil {
                guard archiveCompletedGame() else { return false }
                storage.write(nil, to: .interrupted)
                return true
            }
            // Prefer a pre-existing game on relaunch. Never auto-launch a match engine.
            if storage.contains(.active) { return true }
        }
        if record.result != nil {
            guard archiveCompletedGame() else { return false }
            storage.write(nil, to: .interrupted)
            storage.write(nil, to: .active)
            return true
        }
        let snapshot = SavedGame(
            version: 2,
            humanColor: humanColor.rawValue,
            moves: record.moves.map(\.uci),
            timeControlMinutes: timeControl?.minutes,
            timeControlIncrement: timeControl?.increment,
            clocks: timeControl == nil ? nil : takebacks.clocks,
            whiteSeconds: timeControl == nil ? nil : timeLeft(.white),
            blackSeconds: timeControl == nil ? nil : timeLeft(.black),
            startFEN: record.start.fen,
            isLocalTwoPlayer: boardHoldsMatchGame || isLocalTwoPlayer,
            pgnAnnotations: record.pgnAnnotations.isEmpty ? nil : record.pgnAnnotations,
            eventID: eventID,
            eventHeaders: matchHeaders
        )
        guard let data = try? JSONEncoder().encode(snapshot) else {
            storageError = "The active game could not be encoded for storage."
            return false
        }
        guard storage.write(data, to: boardHoldsMatchGame ? .interrupted : .active) else { return false }
        if !boardHoldsMatchGame { storage.write(nil, to: .interrupted) }
        if record.result == nil { storageError = nil }
        return true
    }

    private func archiveCompletedGame() -> Bool {
        guard let result else { return false }
        var identity = [record.start.fen, record.moves.map(\.uci).joined(separator: " "), result.kind]
        if let intended = record.acceptedClaim?.uci { identity.append(intended) }
        let pgn = annotatedPGN
        let archiveID: String
        var entries = archivedGames
        if boardHoldsMatchGame {
            archiveID = matchGameID
            guard !entries.contains(where: { $0.id == archiveID }) else { return true }
        } else {
            // Keep the legacy kind in component three for historical replay.
            // Games finished here have distinct IDs even on the same day, also
            // when continued from an import. Imports that were already complete
            // use canonical PGN including source headers and annotations.
            identity.append(result.winner?.name ?? "Draw")
            if matchHeaders.isEmpty || !importedFinished {
                identity.append(eventID.uuidString)
                archiveID = identity.joined(separator: "|")
                guard !entries.contains(where: { $0.id == archiveID }) else { return true }
            } else {
                guard !entries.contains(where: { $0.pgn == pgn }) else { return true }
                archiveID = identity.joined(separator: "|") + ArchivedGame.variantMarker + UUID().uuidString
            }
        }
        let entry = ArchivedGame(
            id: archiveID,
            playedAt: Date(),
            result: result.description,
            timeControl: timeControl?.label,
            pgn: pgn,
            engineMatch: boardHoldsMatchGame,
            pgnVersion: 2
        )
        entries.insert(entry, at: 0)
        guard let data = try? storage.encodeLibrary(entries) else {
            storageError = "Completed game could not be encoded for storage."
            return false
        }
        guard storage.write(data, to: .currentLibrary) else { return false }
        archivedGames = entries.sorted { $0.playedAt > $1.playedAt }
        storageError = nil
        return true
    }

    func deleteArchivedGame(id: String) {
        let remaining = archivedGames.filter { $0.id != id }
        guard let data = try? storage.encodeLibrary(remaining) else {
            storageError = "The game library could not be updated."
            return
        }
        guard storage.write(data, to: .currentLibrary) else { return }
        archivedGames = remaining.sorted { $0.playedAt > $1.playedAt }
        storageError = nil
    }

    func loadArchivedGame(_ entry: ArchivedGame) {
        // Before explicit adjudication tags, ordinary IDs carried the native
        // result kind. Old engine matches only ended off-board on time.
        let legacyKind: String?
        if entry.isMatch {
            if entry.result.contains("time ran out") {
                legacyKind = "timeoutWithInsufficientMaterial"
            } else {
                legacyKind = entry.result == "Timeout" || entry.result.contains("lost on time") ? "timeForfeit" : nil
            }
        } else {
            // Native IDs can append a winner or annotation variant after the kind.
            // Combining libraries can also append a variant to any ID, so drop that first.
            let original = entry.originalID
            let parts = original.split(separator: "|", omittingEmptySubsequences: false)
            legacyKind = parts.count >= 3 ? String(parts[2]) : parts.last.map(String.init)
        }
        do {
            let imported = try PGNImporter.replayArchive(
                entry.pgn, version: entry.pgnVersion,
                result: entry.result, adjudication: legacyKind)
            storageError = nil
            loadImportedGame(imported, archive: entry)
        } catch {
            storageError = "This archived PGN could not be reopened. " + error.localizedDescription
        }
    }

    var annotatedPGN: String {
        var comments: [Int: String] = [:]
        for ply in 0...record.moves.count {
            let prefix = record.moves.prefix(ply).map(\.uci).joined(separator: " ")
            let key = [record.start.fen, prefix].joined(separator: "|")
            guard let annotation = annotationsByPosition[key] else { continue }
            let squareTag = annotation.squares.sorted().map { "G\(Sq.name($0))" }.joined(separator: ",")
            let arrowTag = annotation.arrows.map { "G\(Sq.name($0.from))\(Sq.name($0.to))" }.joined(separator: ",")
            let tags = [
                squareTag.isEmpty ? nil : "[%csl \(squareTag)]",
                arrowTag.isEmpty ? nil : "[%cal \(arrowTag)]",
            ].compactMap { $0 }
            let note = annotation.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let comment = ([note] + tags).filter { !$0.isEmpty }.joined(separator: " ")
            if !comment.isEmpty { comments[ply] = comment }
        }
        var headers = ["TimeControl": timeControl?.pgnValue ?? "-", "Annotator": "Epsilon Chess"]
        headers.merge(matchHeaders) { _, match in match }
        return record.exportPGN(headers: headers, commentsByPly: comments)
    }

    private var annotationPositionKey: String {
        [record.start.fen, record.moves.prefix(reviewPly ?? record.moves.count).map(\.uci).joined(separator: " ")]
            .joined(separator: "|")
    }

    private func loadPositionAnnotations() {
        let annotation = annotationsByPosition[annotationPositionKey] ?? BoardPositionAnnotation()
        annotationSquares = annotation.squares
        annotationArrows = annotation.arrows
        annotationNote = annotation.note
        canUndoAnnotation = annotationUndo[annotationPositionKey]?.isEmpty == false
    }

    private func editAnnotations(_ change: (inout BoardPositionAnnotation) -> Void) {
        let before = BoardPositionAnnotation(squares: annotationSquares, arrows: annotationArrows, note: annotationNote)
        var after = before
        change(&after)
        guard after != before else { return }
        annotationUndo[annotationPositionKey, default: []].append((before.squares, before.arrows))
        if annotationUndo[annotationPositionKey]!.count > 100 { annotationUndo[annotationPositionKey]!.removeFirst() }
        savePositionAnnotation(after)
    }

    private func savePositionAnnotation(_ annotation: BoardPositionAnnotation) {
        annotationsByPosition[annotationPositionKey] = annotation
        loadPositionAnnotations()
        guard let data = try? JSONEncoder().encode(annotationsByPosition) else { return }
        UserDefaults.standard.set(data, forKey: "boardAnnotations.v1")
    }

    /// Reverse the last annotation edit on the displayed position. Never touches the game.
    func undoAnnotation() {
        guard let previous = annotationUndo[annotationPositionKey]?.popLast() else { return }
        savePositionAnnotation(
            BoardPositionAnnotation(squares: previous.squares, arrows: previous.arrows, note: annotationNote))
    }

    func toggleAnnotationSquare(_ square: Int) {
        guard (0..<64).contains(square) else { return }
        editAnnotations { $0.squares.formSymmetricDifference([square]) }
    }

    func addAnnotationArrow(from: Int, to: Int) {
        guard (0..<64).contains(from), (0..<64).contains(to), from != to else { return }
        let arrow = BoardAnnotationArrow(from: from, to: to)
        editAnnotations {
            if $0.arrows.contains(arrow) { $0.arrows.removeAll { $0 == arrow } } else { $0.arrows.append(arrow) }
        }
    }

    func removeAnnotationArrows(from square: Int) {
        editAnnotations { $0.arrows.removeAll { $0.from == square } }
    }

    func setAnnotationNote(_ note: String) {
        let text = String(note.prefix(1000))
        guard text != annotationNote else { return }
        savePositionAnnotation(
            BoardPositionAnnotation(squares: annotationSquares, arrows: annotationArrows, note: text))
    }

    func clearAnnotationArrows() { editAnnotations { $0.arrows = [] } }

    func clearAnnotationSquares() { editAnnotations { $0.squares = [] } }

    func clearPositionAnnotations() {
        editAnnotations {
            $0.squares = []
            $0.arrows = []
        }
    }

    var position: Position { reviewedPosition ?? record.current }
    var displayedPositionExplanation: String? {
        guard !competitive || (isReviewing && result != nil) else { return nil }
        return position.positionExplanation
    }
    var displayedReading: PositionReading? {
        displayedPositionExplanation == nil ? nil : position.reading
    }
    var explorerPosition: Position? { explorerRecord?.current }
    /// PGN for the current isolated exploration, with its continuation exported as an
    /// alternative branch from the saved main-line prefix. The active game is never mutated.
    var explorerPGN: String? {
        guard !explorerContinuationUCI.isEmpty,
            let start = Position(fen: explorerStartFEN)
        else { return nil }
        var prefix = GameRecord(start: start)
        for uci in explorerPrefixMoves {
            guard let move = prefix.current.legalMoves().first(where: { $0.uci == uci }),
                prefix.play(move)
            else { return nil }
        }
        let branch = PGNVariation(startingPly: prefix.moves.count, moves: explorerContinuationUCI)
        return prefix.exportPGN(
            headers: ["Annotator": "Epsilon Chess"],
            variations: [branch]
        )
    }

    /// Original position and moves used to validate saved analysis branch ancestry.
    var analysisStartFEN: String { record.start.fen }
    var analysisMainlineMoves: [String] { record.moves.map(\.uci) }

    /// Exports the untouched active game with every compatible saved analysis branch attached.
    func analysisPGN(variations: [PGNVariation]) -> String {
        record.exportPGN(
            headers: matchHeaders.merging(["Annotator": "Epsilon Chess"]) { _, value in value }, variations: variations)
    }

    var explorerMoves: [String] { explorerRecord?.sanMoves ?? [] }
    var explorerContinuationSAN: [String] {
        guard let root = explorerRoot, let line = explorerRecord else { return [] }
        return line.sanMoves.dropFirst(root.moves.count).map { $0 }
    }
    var explorerRootFEN: String? { explorerRoot?.current.fen }
    var explorerContinuationUCI: [String] {
        guard let root = explorerRoot, let line = explorerRecord else { return [] }
        return line.moves.dropFirst(root.moves.count).map(\.uci)
    }
    var explorerVariationStartFEN: String { explorerStartFEN }
    var explorerVariationPrefixMoves: [String] { explorerPrefixMoves }
    var explorerLegalMoves: [Move] { explorerRecord?.current.legalMoves() ?? [] }
    var explorerOpening: Opening? { explorerRecord?.opening }

    func beginOpeningExplorer() {
        let rootPly = reviewPly ?? record.moves.count
        explorerStartFEN = record.start.fen
        explorerPrefixMoves = record.moves.prefix(rootPly).map(\.uci)
        explorerRoot = record.fork(atPly: rootPly)
        explorerRecord = explorerRoot?.fork(atPly: explorerRoot?.moves.count ?? 0)
    }

    /// Restore a saved branch from its original game start, prefix and continuation.
    @discardableResult
    func loadExplorerVariation(startFEN: String, prefixMoves: [String], continuationMoves: [String]) -> Bool {
        guard let start = Position(fen: startFEN) else { return false }
        var root = GameRecord(start: start)
        for uci in prefixMoves {
            guard let move = root.current.legalMoves().first(where: { $0.uci == uci }),
                root.play(move)
            else { return false }
        }
        guard var line = root.fork(atPly: root.moves.count) else { return false }
        for uci in continuationMoves {
            guard let move = line.current.legalMoves().first(where: { $0.uci == uci }),
                line.play(move)
            else { return false }
        }
        // Loading a saved line positions the explorer at its end. New analysis is
        // therefore saved as a child whose prefix includes the loaded parent's moves.
        explorerStartFEN = startFEN
        explorerPrefixMoves = prefixMoves + continuationMoves
        explorerRoot = line.fork(atPly: line.moves.count)
        explorerRecord = line
        return explorerRoot != nil
    }

    /// Deliberately replace the main line with the explored variation.
    /// A timed game's clocks restart from the configured control after promotion.
    @discardableResult
    func promoteExplorerVariation() -> Bool {
        guard let line = explorerRecord else { return false }
        if isEngineMatchRunning { stopEngineMatch() }
        engineCancellation?.cancel()
        engineCancellation = nil
        engineMatchError = nil
        stopAnalysis()
        thinkingID += 1
        gameID += 1
        isThinking = false
        eventID = UUID()
        matchHeaders = [:]
        record = line
        reviewMove(nil)
        loadPositionAnnotations()
        selected = nil
        pendingMove = nil
        premoves.removeAll()
        promotionChoices = nil
        recordedChoice = nil
        hint = nil
        drawOfferReply = nil
        drawOfferedAt = nil
        remaining = timeControl.map { [.white: $0.seconds, .black: $0.seconds] } ?? [:]
        turnStart = timeControl != nil && record.moves.count >= 2 && result == nil ? Date() : nil
        now = Date()
        persistGame()
        if timeControl != nil { startClockTask() }
        engineMoveIfNeeded()
        return true
    }

    func exploreOpeningMove(_ move: Move) {
        guard var game = explorerRecord else { return }
        _ = game.play(move)
        explorerRecord = game
    }

    func undoOpeningExplorerMove() {
        guard var game = explorerRecord, let root = explorerRoot,
            game.moves.count > root.moves.count
        else { return }
        game.undo()
        explorerRecord = game
    }

    func resetOpeningExplorer() {
        guard let explorerRoot else { return }
        explorerRecord = explorerRoot.fork(atPly: explorerRoot.moves.count)
    }
    var result: GameResult? { record.result }
    var lastMove: Move? { isReviewing ? reviewedLastMove : record.moves.last }
    var isReviewing: Bool { reviewPly != nil }
    var isHumanTurn: Bool {
        !isEngineMatchRunning && !isReviewing && result == nil && !isThinking
            && (isLocalTwoPlayer || position.sideToMove == humanColor)
    }

    /// Navigate the recorded main line without mutating the live game or its clocks.
    func reviewMove(_ ply: Int?) {
        // A queued history action must not dismiss a promotion, even at the latest ply.
        guard promotionChoices == nil else { return }
        guard !isEngineMatchRunning || isBetweenMatchGames else { return }
        guard let ply else {
            boardMotion = nil
            promotionChoices = nil
            reviewPly = nil
            reviewedPosition = nil
            reviewedLastMove = nil
            requestDisplayedQuality()
            loadPositionAnnotations()
            selected = nil
            return
        }
        // Do not interrupt an in-flight engine or draw-offer task; its completion is tied to the live position.
        guard !isThinking && !isConsideringDraw else { return }
        let target = min(max(0, ply), record.moves.count)
        // The last move of a completed competitive game must be reviewable
        // without silently returning to the (feedback-disabled) live view.
        if target == record.moves.count && !(competitive && result != nil) {
            reviewMove(nil)
            return
        }
        // Move replay cannot reconstruct a resignation, flag fall or agreed draw.
        // Keep the adjudicated snapshot while remaining in post-game review.
        guard let historical = target == record.moves.count ? record.current : record.position(atPly: target) else {
            return
        }
        premoves.removeAll()
        #if os(macOS)
        commentary.review()
        reactions.cancel()
        #endif
        boardMotion = nil
        reviewPly = target
        reviewedPosition = historical
        requestDisplayedQuality()
        reviewedLastMove = target > 0 ? record.moves[target - 1] : nil
        loadPositionAnnotations()
        selected = nil
        pendingMove = nil
        promotionChoices = nil
    }
    var activePlayerColor: PieceColor { isLocalTwoPlayer ? position.sideToMove : humanColor }
    /// Casual games only. Rated and online games must be created as competitive.
    private var permitsTakebacks: Bool {
        !competitive && settings.allowTakebacks && !isEngineMatchRunning && !isReviewing
            // A finished engine match stays on the board as a record of that match.
            && (matchHeaders.isEmpty || timeControl == nil)
    }
    /// The move count one Undo returns to, or nil when there is nothing to take back.
    private var undoTarget: Int? {
        guard permitsTakebacks else { return nil }
        // A resignation, agreed draw or claim is taken back alone. After a flag fall the
        // same position has no time left, so go back to the turn before it.
        if record.adjudication != nil, timeControl == nil || flaggedColor == nil { return record.moves.count }
        return TakebackHistory.target(in: record, human: isLocalTwoPlayer ? nil : humanColor)
    }
    var canUndo: Bool { undoTarget != nil }

    var canUndoAndResetClock: Bool {
        canUndo && !isLocalTwoPlayer && !boardHoldsMatchGame && timeControl != nil && flaggedColor == humanColor
            && timeoutMessage != nil
    }

    var canRedo: Bool { permitsTakebacks && !takebacks.undone.isEmpty }
    var canResign: Bool { !isEngineMatchRunning && !isReviewing && result == nil && !record.moves.isEmpty }
    private var casualEpsilonTurn: Bool {
        !competitive && !isLocalTwoPlayer && isHumanTurn && settings.engineChoice == .epsilon
    }

    var canOfferDraw: Bool {
        casualEpsilonTurn && epsilonOffer == nil && promotionChoices == nil && !isConsideringDraw
            && (!record.moves.isEmpty || DrawTablebase.eligible(position)) && drawOfferedAt != record.moves.count
    }

    /// White at the bottom unless the player has Black, inverted by `flipped`.
    var whiteAtBottom: Bool { (humanColor == .white) != flipped }

    // Progress counts completed games. Keep the colors of the game still on screen.
    private var displayedMatchIndex: Int {
        isBetweenMatchGames ? engineMatchProgress - 1 : engineMatchProgress
    }

    var engineMatchWhiteName: String {
        guard let settings = activeEngineMatchSettings else { return "White" }
        return EngineMatchSchedule.firstEngineColor(
            gameIndex: displayedMatchIndex, startsWhite: settings.firstEngineStartsWhite) == .white
            ? settings.firstEngine.name : settings.secondEngine.name
    }

    var engineMatchBlackName: String {
        guard let settings = activeEngineMatchSettings else { return "Black" }
        return EngineMatchSchedule.firstEngineColor(
            gameIndex: displayedMatchIndex, startsWhite: settings.firstEngineStartsWhite) == .white
            ? settings.secondEngine.name : settings.firstEngine.name
    }
    var legalTargets: Set<Int> {
        guard let s = selected else { return [] }
        return Set(position.legalMoves().filter { $0.from == s }.map(\.to))
    }

    /// A time forfeit is a draw when the opponent lacks mating material.
    var timeoutMessage: String? {
        guard let flaggedColor, let result else { return nil }
        if result.kind == "timeForfeit" {
            guard let winner = result.winner else { return result.description }
            return "\(winner.name) wins on time. \(flaggedColor.name)’s clock expired."
        }
        if result.kind == "timeoutWithInsufficientMaterial" {
            return
                "Draw on time. \(flaggedColor.name)’s clock expired, but \(flaggedColor.opposite.name) cannot checkmate."
        }
        return nil
    }

    var status: String {
        if let engineMatchError { return engineMatchError }
        if isBetweenMatchGames, !isReviewing, let result {
            return "Game \(engineMatchProgress) · \(timeoutMessage ?? result.description)"
        }
        if isEngineMatchRunning, !isBetweenMatchGames, let settings = activeEngineMatchSettings {
            return
                "Engine match · Game \(engineMatchProgress + 1) of \(settings.games) · \(position.sideToMove.name) thinking"
        }
        if reviewPly == record.moves.count, let result { return "Review · \(result.description)" }
        if let reviewPly {
            let history = HistoryRows(count: record.moves.count, blackStarts: record.start.sideToMove == .black)
            return history.reviewTitle(ply: reviewPly, firstMove: record.start.fullmoveNumber)
        }
        if let timeoutMessage { return timeoutMessage }
        if let result { return result.description }
        if isConsideringDraw { return "Considering your draw offer…" }
        if isThinking { return "Thinking…" }
        if let drawOfferReply { return drawOfferReply }
        let side =
            isLocalTwoPlayer
            ? "\(position.sideToMove.name) to move"
            : (position.sideToMove == humanColor ? "Your move" : "Computer to move")
        return position.isInCheck ? "\(side): check." : "\(side)."
    }

    var canQueuePremove: Bool {
        !isEngineMatchRunning && settings.enablePremoves && !isLocalTwoPlayer && !isReviewing && result == nil
            && isThinking && position.sideToMove != humanColor
    }

    func tap(_ square: Int) {
        guard promotionChoices == nil else { return }
        if canQueuePremove {
            if selected == nil, premoves.contains(where: { $0.from == square }) {
                cancelPremove()
                return
            }
            if premoveBoard[square]?.color == humanColor {
                selected = selected == square ? nil : square
            } else if let from = selected, from != square {
                queuePremove(from: from, to: square)
            }
            return
        }
        guard isHumanTurn else { return }
        if let from = selected {
            let options = position.legalMoves().filter { $0.from == from && $0.to == square }
            if !options.isEmpty {
                requestMove(options)
                return
            }
        }
        if let piece = position.board[square], piece.color == activePlayerColor {
            selected = square == selected ? nil : square
        } else {
            selected = nil
        }
    }

    var draggableColor: PieceColor? {
        isHumanTurn || canQueuePremove ? activePlayerColor : nil
    }

    /// Starts a drag from `square` if it holds one of the player's pieces on their turn.
    /// The piece becomes the selection, so its legal targets show while dragging.
    func beginDrag(_ square: Int) -> Bool {
        guard promotionChoices == nil, let piece = premoveBoard[square], piece.color == draggableColor else {
            return false
        }
        selected = square
        return true
    }

    /// Ends a drag. A drop on a legal square plays the move (asking for the piece on a promotion);
    /// any other drop puts the piece back and keeps it selected, so a click can still finish the move.
    func drop(from: Int, to: Int?) {
        guard promotionChoices == nil else { return }
        if canQueuePremove {
            guard let to, to != from, premoveBoard[from]?.color == humanColor,
                premoveBoard[to]?.color != humanColor
            else { selected = nil; return }
            queuePremove(from: from, to: to)
            return
        }
        guard isHumanTurn, let to, to != from else { return }
        let options = position.legalMoves().filter { $0.from == from && $0.to == to }
        requestMove(options)
    }

    private func queuePremove(from: Int, to: Int) {
        selected = nil
        guard premoves.count < Self.premoveLimit else { return }
        let lastRank = humanColor == .white ? 7 : 0
        if !settings.autoQueen, premoveBoard[from]?.kind == .pawn,
            Sq.rank(from) == (humanColor == .white ? 6 : 1),
            Sq.rank(to) == lastRank, abs(Sq.file(from) - Sq.file(to)) <= 1
        {
            promotionChoices = Promotion(from: from, to: to, color: humanColor, isPremove: true)
        } else {
            // Unspecified promotion resolves to queen after the engine replies.
            premoves.append(Move(from: from, to: to))
        }
    }

    private func requestMove(_ options: [Move]) {
        guard let first = options.first else { return }
        if options.count == 1 {
            requestPlay(first)
        } else if settings.autoQueen, let queen = options.first(where: { $0.promotion == .queen }) {
            requestPlay(queen)
        } else {
            pendingMove = nil
            selected = first.from
            promotionChoices = Promotion(from: first.from, to: first.to, color: activePlayerColor, isPremove: false)
        }
    }

    private func requestPlay(_ move: Move) {
        if settings.confirmMove { pendingMove = move } else { play(move) }
    }

    func confirmPendingMove() {
        guard let move = pendingMove, isHumanTurn else { return }
        pendingMove = nil
        play(move)
    }

    func cancelPendingMove() {
        if pendingMove != nil { premoves.removeAll() }
        pendingMove = nil
    }
    func cancelPremove() {
        premoves.removeAll()
        selected = nil
        promotionChoices = nil
    }

    func choosePromotion(_ kind: PieceKind, for choice: Promotion) {
        guard choice.id == promotionChoices?.id, Promotion.kinds.contains(kind) else { return }
        promotionChoices = nil
        selected = nil
        let move = Move(from: choice.from, to: choice.to, promotion: kind)
        if choice.isPremove && canQueuePremove {
            if premoves.count < Self.premoveLimit { premoves.append(move) }
        } else if isHumanTurn, choice.color == activePlayerColor,
            let legal = PremoveResolver.resolve(move, in: position, for: choice.color)
        {
            requestPlay(legal)
        }
    }

    /// Seconds left on `color`'s clock, or nil in an untimed game.
    func timeLeft(_ color: PieceColor) -> Double? {
        guard timeControl != nil, let base = remaining[color] else { return nil }
        guard let turnStart, result == nil, record.current.sideToMove == color else { return base }
        return max(0, base - now.timeIntervalSince(turnStart))
    }

    /// Whether `color`'s clock is running now.
    func clockRunning(_ color: PieceColor) -> Bool {
        turnStart != nil && result == nil && record.current.sideToMove == color
    }

    /// Plays a move and does the clock accounting: the mover is charged for the turn and gets the increment.
    /// Clocks start once both sides have made their first move.
    private func commit(
        _ move: Move, speaker: MoveSpeaker = .human, learnMove: Bool = true, automaticPremove: Bool = false
    ) -> Bool {
        stopAnalysis()
        let positionBefore = record.current
        let mover = positionBefore.sideToMove
        var left: Double?
        if let tc = timeControl {
            var t = remaining[mover, default: tc.seconds]
            if automaticPremove {
                guard t > 0.1 else {
                    flagFall(mover)
                    return false
                }
                t -= 0.1
            } else if let turnStart {
                t -= Date().timeIntervalSince(turnStart)
            }
            // A move made after the flag fell does not count, even between clock ticks.
            if turnStart != nil && t <= 0 {
                flagFall(mover)
                return false
            }
            takebacks.clocks[record.moves.count] = ClockReading(remaining)
            left = t + ((isEngineMatchRunning || record.moves.count >= 2) ? tc.increment : 0)
        }
        guard record.play(move) else { return false }
        activeDrawOffer = nil
        drawOfferedAt = nil
        #if os(macOS)
        if permitsCommentary {
            commentary.startIfAutomatic()
            commentary.advance(to: record.moves.count)
            if record.current.isCheckmate {
                commentary.call(
                    before: positionBefore, move: move, speaker: speaker,
                    quality: nil, ply: record.moves.count)
            }
        }
        #endif
        requestQuality(before: positionBefore, move: move, ply: record.moves.count, speaker: speaker)
        if settings.soundsEnabled {
            let after = record.current
            let cue: ChessSoundEffects.Cue
            if after.isCheckmate {
                cue = .checkmate
            } else if after.isInCheck {
                cue = .check
            } else if move.isCastle {
                cue = .castle
            } else if positionBefore.board[move.to] != nil || move.isEnPassant {
                cue = .capture
            } else if move.promotion != nil {
                cue = .promotion
            } else {
                cue = .move
            }
            ChessSoundEffects.shared.play(cue, volume: settings.moveVolume)
        }
        boardMotion = BoardMotion(move: move, before: positionBefore)
        loadPositionAnnotations()
        if learnMove && !isEngineMatchRunning && settings.learnOpeningMoves {
            LearnedOpeningBookStore.shared.record(position: positionBefore, move: move)
        }
        if let left { remaining[mover] = left }
        if timeControl != nil {
            turnStart = (isEngineMatchRunning || record.moves.count >= 2) && result == nil ? Date() : nil
            now = Date()
        }
        persistGame()
        return true
    }

    /// `side` ran out of time: stop everything and record the result.
    private func flagFall(_ side: PieceColor) {
        guard result == nil else { return }
        activeDrawOffer = nil
        flaggedColor = side
        if settings.soundsEnabled { ChessSoundEffects.shared.play(.timeout, volume: settings.moveVolume) }
        engineCancellation?.cancel()
        engineCancellation = nil
        thinkingID += 1
        isThinking = false
        selected = nil
        promotionChoices = nil
        turnStart = nil
        takebacks.clocks[record.moves.count] = ClockReading(remaining)
        remaining[side] = 0
        cancelPremove()
        pendingMove = nil
        record.flagFell(side)
        persistGame()
        if isEngineMatchRunning { completeEngineMatchGame() }
    }

    /// Stops both clocks, charging the side to move for the time used.
    private func stopClocks(at instant: Date = Date()) {
        if let turnStart, timeControl != nil {
            remaining[record.current.sideToMove, default: 0] -= instant.timeIntervalSince(turnStart)
        }
        turnStart = nil
    }

    private var clockDeadline: Date? {
        guard let turnStart, timeControl != nil, result == nil,
            let seconds = remaining[record.current.sideToMove]
        else { return nil }
        return turnStart.addingTimeInterval(seconds)
    }

    @discardableResult
    func adjudicateExpiry(at instant: Date) -> Bool {
        guard let deadline = clockDeadline, instant >= deadline else { return false }
        flagFall(record.current.sideToMove)
        return true
    }

    /// Ticks the display and ends the game when a flag falls.
    private func startClockTask() {
        let game = gameID
        clockTask?.cancel()
        // A discarded game must not keep ticking and saving after its last owner leaves.
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.gameID == game,
                    self.timeControl != nil, self.result == nil
                else { return }
                let previousSecond = Int(self.now.timeIntervalSince1970)
                self.now = Date()
                if Int(self.now.timeIntervalSince1970) != previousSecond { self.persistGame() }
                self.adjudicateExpiry(at: self.now)
            }
        }
    }

    func resign() {
        guard canResign else { return }
        activeDrawOffer = nil
        engineCancellation?.cancel()
        engineCancellation = nil
        stopClocks()
        thinkingID += 1
        isThinking = false
        selected = nil
        promotionChoices = nil
        hint = nil
        cancelPremove()
        pendingMove = nil
        record.resign(isLocalTwoPlayer ? position.sideToMove : humanColor)
        persistGame()
    }

    // A local rules action only. Never suggest intended moves in competitive play.
    var availableClaims: [DrawClaim] {
        guard !competitive, isHumanTurn, !isConsideringDraw, promotionChoices == nil else { return [] }
        return record.drawClaims
    }

    func claimDraw(_ claim: DrawClaim) {
        guard availableClaims.contains(claim) else { return }
        let side = record.current.sideToMove
        let instant = Date()
        if let turnStart, let left = remaining[side], instant.timeIntervalSince(turnStart) >= left {
            flagFall(side)
            return
        }
        guard record.claimDraw(claim) else { return }
        if let turnStart { remaining[side, default: 0] -= instant.timeIntervalSince(turnStart) }
        turnStart = nil
        selected = nil
        pendingMove = nil
        cancelPremove()
        hint = nil
        drawOfferReply = nil
        persistGame()
    }

    private func clearDrawOffers() {
        epsilonOffer = nil
        activeDrawOffer = nil
    }

    private func afterEpsilonMove() {
        let ply = record.moves.count
        executePremoveIfPossible()
        guard record.moves.count == ply, casualEpsilonTurn, !offeredThisGame else { return }
        guard promotionChoices == nil, DrawTablebase.local(position) == true else { return }
        offeredThisGame = true
        epsilonOffer = UUID()
    }

    func answerDraw(_ id: UUID, accept: Bool) {
        guard epsilonOffer == id, casualEpsilonTurn else { return }
        epsilonOffer = nil
        if accept { agreeDraw(at: Date()) }
    }

    func offerDraw() {
        guard let finish = beginDrawOffer() else { return }
        finish(DrawTablebase.local(position) == true)
    }

    /// A delayed reply belongs only to this offer, even after undo or a repeated position.
    func beginDrawOffer(clock: @escaping () -> Date = { Date() }) -> (@MainActor (Bool) -> Void)? {
        guard canOfferDraw else { return nil }
        clearDrawOffers()
        let id = UUID()
        activeDrawOffer = id
        drawOfferedAt = record.moves.count
        drawOfferReply = nil
        return { [weak self] accepts in
            guard let self, self.activeDrawOffer == id else { return }
            self.activeDrawOffer = nil
            guard self.casualEpsilonTurn else { return }
            if accepts {
                self.agreeDraw(at: clock())
            } else {
                self.drawOfferReply = "Draw declined. Your move."
            }
        }
    }

    private func agreeDraw(at instant: Date) {
        // Charge the same instant we checked, including flags between ticks.
        let side = record.current.sideToMove
        if let start = turnStart, let left = remaining[side], instant.timeIntervalSince(start) >= left {
            flagFall(side)
            return
        }
        stopClocks(at: instant)
        selected = nil
        hint = nil
        promotionChoices = nil
        pendingMove = nil
        record.agreeDraw()
        persistGame()
    }

    func play(_ move: Move) {
        play(move, automaticPremove: false)
    }

    private func play(_ move: Move, automaticPremove: Bool) {
        guard !isEngineMatchRunning else { return }
        engineMatchError = nil
        drawOfferReply = nil
        selected = nil
        promotionChoices = nil
        pendingMove = nil
        hint = nil
        guard commit(move, automaticPremove: automaticPremove), result == nil else {
            cancelPremove()
            return
        }
        engineMoveIfNeeded()
    }

    var canImportGame: Bool {
        !competitive && !isEngineMatchRunning && promotionChoices == nil && pendingMove == nil
    }

    private var hasGameToLose: Bool {
        result != nil || !record.moves.isEmpty || record.start.fen != Position.startFEN || isThinking
            || timeControl != nil || isLocalTwoPlayer
    }

    // A finished match can leave a different game in the active slot.
    var hasEarlierSavedGame: Bool { result != nil && storage.contains(.active) }

    /// Ask before replacing an unfinished game, or a finished one that never reached the library.
    func permitsReplacement(confirm: () -> Bool) -> Bool {
        guard canImportGame else { return false }
        guard hasEarlierSavedGame || (hasGameToLose && (result == nil || !isCurrentGameSaved)) else { return true }
        // A modal confirmation can run the event loop while a clock or reply is pending.
        let originalGame = gameID
        let originalMoves = record.moves
        let originalResult = result
        return confirm() && gameID == originalGame && result == originalResult && record.moves == originalMoves
            && canImportGame
    }

    /// A match leaves a saved game in storage, so only an unsaved one is at risk.
    func permitsMatchStart(confirm: () -> Bool) -> Bool {
        isCurrentGameSaved || !hasGameToLose || permitsReplacement(confirm: confirm)
    }

    func importPGN(read: () throws -> String?, confirm: () -> Bool) throws {
        guard canImportGame else { return }
        guard let source = try read() else { throw PGNImportError.emptyGame }
        let imported = try PGNImporter.importGame(source)
        guard permitsReplacement(confirm: confirm) else { return }
        loadImportedGame(imported)
    }

    /// Replace the current game with a validated PGN main line.
    func loadImportedGame(_ imported: ImportedPGN, archive: ArchivedGame? = nil) {
        if isEngineMatchRunning { stopEngineMatch() }
        engineCancellation?.cancel()
        engineCancellation = nil
        engineMatchError = nil
        stopAnalysis()
        thinkingID += 1
        gameID += 1
        isThinking = false
        record = imported.game
        flaggedColor = nil
        eventID = UUID()
        matchHeaders = imported.headers
        // An absent date must not become a new event on tomorrow's reimport.
        if matchHeaders["Date"] == nil { matchHeaders["Date"] = "????.??.??" }
        // Older local archives automatically ended at three occurrences or
        // 100 halfmoves. Only restore those results when the rules still agree.
        if let archive, imported.resultToken == "1/2-1/2",
            let legacy = record.drawClaims.first(where: { $0.uci == nil && $0.reason == archive.result })
        {
            record.claimDraw(legacy)
        }
        if archive != nil {
            do { try imported.finishArchivedDraw(in: &record) } catch {
                storageError = "This archived draw could not be restored."
            }
        }
        if record.result?.kind == "timeForfeit" {
            flaggedColor = record.result?.winner?.opposite
        } else if record.result?.kind == "timeoutWithInsufficientMaterial" {
            flaggedColor = record.current.sideToMove
        }
        importedFinished = record.result != nil
        reviewMove(nil)
        humanColor = record.current.sideToMove
        isLocalTwoPlayer = false
        selected = nil
        pendingMove = nil
        premoves.removeAll()
        promotionChoices = nil
        recordedChoice = nil
        hint = nil
        drawOfferReply = nil
        drawOfferedAt = nil
        timeControl = nil
        remaining = [:]
        turnStart = nil
        now = Date()
        if archive == nil { persistGame() } else { isCurrentGameSaved = true }
    }

    func loadPosition(_ start: Position) {
        if isEngineMatchRunning { stopEngineMatch() }
        engineCancellation?.cancel()
        engineCancellation = nil
        engineMatchError = nil
        stopAnalysis()
        thinkingID += 1
        gameID += 1
        isThinking = false
        eventID = UUID()
        matchHeaders = [:]
        record = GameRecord(start: start)
        flaggedColor = nil
        reviewMove(nil)
        humanColor = start.sideToMove
        isLocalTwoPlayer = false
        flipped = false
        selected = nil
        pendingMove = nil
        premoves.removeAll()
        promotionChoices = nil
        recordedChoice = nil
        hint = nil
        drawOfferReply = nil
        drawOfferedAt = nil
        timeControl = preferredTimeControl
        remaining = timeControl.map { [.white: $0.seconds, .black: $0.seconds] } ?? [:]
        turnStart = nil
        now = Date()
        if timeControl != nil { startClockTask() }
        persistGame()
        engineMoveIfNeeded()
    }

    @discardableResult
    func startEngineMatch(_ draft: EngineMatchSettings) -> Bool {
        var configuration = draft
        configuration.eloLimit = draft.effectiveEloLimit
        guard (2...20).contains(configuration.games), configuration.games.isMultiple(of: 2),
            configuration.minutes.isFinite, (1...60).contains(configuration.minutes),
            configuration.increment.isFinite, (0...60).contains(configuration.increment)
        else {
            engineMatchError = "Choose an even number of games (2–20) and a valid time control."
            return false
        }
        #if os(macOS)
        for side in [configuration.firstEngine, configuration.secondEngine] where side.choice == .external {
            if let problem = EngineFile.problem(side.executablePath) {
                engineMatchError = problem
                return false
            }
        }
        #else
        if configuration.firstEngine.choice == .external || configuration.secondEngine.choice == .external {
            engineMatchError = "External UCI engines are available in the macOS app only."
            return false
        }
        #endif

        if isEngineMatchRunning { stopEngineMatch(message: "Previous match stopped.") }
        // A relaunched match position is local play, but before its first
        // autosave the only copy may still be in the slot this match will use.
        guard storage.preserveInterruptedGame() else {
            engineMatchError = "Could not preserve the interrupted game. Reopen the app before starting another match."
            return false
        }
        stopAnalysis()
        preferredEngineMatchSettings = configuration
        persistEngineMatchSettings()
        activeEngineMatchSettings = configuration
        engineMatchGames = []
        engineMatchProgress = 0
        flipped = false
        engineMatchStartedAt = Date()
        engineMatchError = nil
        isEngineMatchRunning = true
        beginNextEngineMatchGame()
        return true
    }

    func requestMatchStop(confirmDiscard: () -> Bool) {
        guard isEngineMatchRunning else { return }
        if storage.contains(.active) {
            // A modal dialog can outlive the game it was opened for.
            let originalGame = gameID
            guard confirmDiscard(), gameID == originalGame else { return }
        }
        stopEngineMatch()
    }

    func stopEngineMatch(message: String? = nil) {
        guard isEngineMatchRunning else { return }
        if isBetweenMatchGames {
            if isReviewing { reviewMove(nil) }
            isBetweenMatchGames = false
            // The completed game is already archived. Keep its identity and final clocks.
            if !storage.contains(.active) {
                isEngineMatchRunning = false
                activeEngineMatchSettings = nil
                engineMatchError = message
                return
            }
        }
        engineCancellation?.cancel()
        engineCancellation = nil
        thinkingID += 1
        gameID += 1
        isThinking = false
        stopClocks()
        isEngineMatchRunning = false
        activeEngineMatchSettings = nil
        isLocalTwoPlayer = true
        matchHeaders = [:]
        humanColor = .white
        if storage.contains(.active) {
            engineMatchError = message
            timeControl = nil
            remaining = [:]
            flaggedColor = nil
            recordedChoice = nil
            restoreSavedGame()
            loadPositionAnnotations()
            return
        }
        engineMatchError = message ?? "Match stopped. The current position is saved as a local game."
        // The match clock task belongs to the previous gameID. Resume as a timed local game.
        now = Date()
        if timeControl != nil, result == nil {
            turnStart = record.moves.count >= 2 ? now : nil
            startClockTask()
        }
        persistGame()
    }

    func advanceEngineMatch() {
        guard isEngineMatchRunning, isBetweenMatchGames, record.result != nil,
            let settings = activeEngineMatchSettings, engineMatchProgress < settings.games
        else { return }
        beginNextEngineMatchGame()
    }

    private func beginNextEngineMatchGame() {
        guard let configuration = activeEngineMatchSettings else { return }
        isBetweenMatchGames = false
        engineCancellation?.cancel()
        engineCancellation = nil
        thinkingID += 1
        gameID += 1
        matchBoardID = gameID
        let firstIsEpsilon = configuration.firstEngine.choice == .epsilon
        if firstIsEpsilon != (configuration.secondEngine.choice == .epsilon) {
            let first = EngineMatchSchedule.firstEngineColor(
                gameIndex: engineMatchProgress,
                startsWhite: configuration.firstEngineStartsWhite)
            matchBoardEpsilonSide = firstIsEpsilon ? first : first.opposite
        } else {
            matchBoardEpsilonSide = nil
        }
        isThinking = false
        eventID = UUID()
        matchGameID = UUID().uuidString
        matchHeaders = [
            "Event": "Epsilon Chess Engine Match", "White": engineMatchWhiteName,
            "Black": engineMatchBlackName,
        ]
        record = GameRecord()
        flaggedColor = nil
        reviewPly = nil
        reviewedPosition = nil
        reviewedLastMove = nil
        loadPositionAnnotations()
        humanColor = .white
        isLocalTwoPlayer = false
        selected = nil
        pendingMove = nil
        premoves.removeAll()
        promotionChoices = nil
        recordedChoice = nil
        hint = nil
        drawOfferReply = nil
        drawOfferedAt = nil
        let matchTimeControl = configuration.timeControl
        timeControl = matchTimeControl
        remaining = [.white: matchTimeControl.seconds, .black: matchTimeControl.seconds]
        turnStart = Date()
        now = Date()
        persistGame()
        startClockTask()
        engineMoveIfNeeded()
    }

    private func completeEngineMatchGame() {
        guard !isBetweenMatchGames, let configuration = activeEngineMatchSettings, record.result != nil else { return }
        let firstColor = EngineMatchSchedule.firstEngineColor(
            gameIndex: engineMatchProgress, startsWhite: configuration.firstEngineStartsWhite)
        let resultToken = annotatedPGN.split(whereSeparator: \.isWhitespace).last.map { String($0) } ?? "*"
        guard ["1-0", "0-1", "1/2-1/2"].contains(resultToken) else {
            stopEngineMatch(message: "Engine match result could not be recorded.")
            return
        }
        let gameReport = EngineMatchGameReport(
            id: matchGameID,
            gameNumber: engineMatchProgress + 1,
            firstEngine: configuration.firstEngine.name,
            secondEngine: configuration.secondEngine.name,
            firstEngineColor: firstColor == .white ? "White" : "Black",
            resultCode: resultToken,
            playedAt: Date(),
            pgn: annotatedPGN
        )
        if learnsFromMatch { lessons.record(id: matchGameID, game: record) }
        engineMatchGames.append(gameReport)
        engineMatchProgress += 1
        engineCancellation = nil

        if engineMatchProgress < configuration.games {
            // The next game would replace this one, so keep it on the board.
            guard isCurrentGameSaved else {
                isEngineMatchRunning = false
                activeEngineMatchSettings = nil
                engineMatchError =
                    "Match stopped because the finished game could not be saved. Save it as PGN to keep it."
                return
            }
            if configuration.pauseAfterGame == true {
                clockTask?.cancel()
                isBetweenMatchGames = true
            } else {
                beginNextEngineMatchGame()
            }
            return
        }

        let report = EngineMatchReport(
            id: UUID().uuidString,
            startedAt: engineMatchStartedAt ?? Date(),
            completedAt: Date(),
            settings: configuration,
            games: engineMatchGames
        )
        engineMatchReports.insert(report, at: 0)
        if engineMatchReports.count > 50 { engineMatchReports = Array(engineMatchReports.prefix(50)) }
        latestEngineMatchReport = report
        persistEngineMatchReports()
        isEngineMatchRunning = false
        activeEngineMatchSettings = nil
        engineMatchError = nil
    }

    func newGame(as color: PieceColor) { startNewGame(as: color, localTwoPlayer: false) }

    func newLocalGame() { startNewGame(as: .white, localTwoPlayer: true) }

    private func startNewGame(as color: PieceColor, localTwoPlayer: Bool) {
        if isEngineMatchRunning { stopEngineMatch() }
        engineCancellation?.cancel()
        engineCancellation = nil
        engineMatchError = nil
        stopAnalysis()
        thinkingID += 1
        gameID += 1
        isThinking = false
        eventID = UUID()
        matchHeaders = [:]
        record = GameRecord()
        flaggedColor = nil
        reviewMove(nil)
        humanColor = color
        isLocalTwoPlayer = localTwoPlayer
        flipped = false
        selected = nil
        pendingMove = nil
        premoves.removeAll()
        promotionChoices = nil
        recordedChoice = nil
        hint = nil
        drawOfferReply = nil
        drawOfferedAt = nil
        timeControl = preferredTimeControl
        remaining = timeControl.map { [.white: $0.seconds, .black: $0.seconds] } ?? [:]
        turnStart = nil
        now = Date()
        if timeControl != nil { startClockTask() }
        persistGame()
        engineMoveIfNeeded()
    }

    /// Takes back one move, or the player's move and the reply to it. Redo restores both.
    func undo() {
        takeBack(resetHumanClock: false)
    }

    func undoAndResetClock() {
        guard canUndoAndResetClock else { return }
        takeBack(resetHumanClock: true)
    }

    private func takeBack(resetHumanClock: Bool) {
        guard let target = undoTarget, var game = record.fork(atPly: target) else { return }
        game.restorePGNAnnotations(record.pgnAnnotations)
        stopClocks()
        // Records share their native game when copied, so keep this one and continue on the fork.
        let point = TakebackHistory.Point(
            record: record, remaining: remaining, clocks: takebacks.clocks,
            flaggedColor: flaggedColor, choice: recordedChoice, headers: matchHeaders)
        var clocks = remaining
        if target < record.moves.count {
            clocks = takebacks.reading(at: target)?.seconds ?? remaining
            hint = nil
            recordedChoice = nil
            if let offer = drawOfferedAt, offer > target { drawOfferedAt = nil }
        }
        // Reset only the human clock, using the active game's base time before play resumes.
        if resetHumanClock, let timeControl {
            clocks[humanColor] = timeControl.seconds
        }
        takebacks.clocks = takebacks.clocks.filter { $0.key < target }
        flaggedColor = nil
        matchHeaders = [:]
        show(game, clocks: clocks, undone: takebacks.undone + [point])
    }

    func redo() {
        guard canRedo, let point = takebacks.undone.last else { return }
        let before = record.moves.count
        stopClocks()
        if point.record.moves.count > before { hint = nil }
        takebacks.clocks = point.clocks
        flaggedColor = point.flaggedColor
        recordedChoice = point.choice
        matchHeaders = point.headers
        show(point.record, clocks: point.remaining, undone: takebacks.undone.dropLast())
        for ply in before..<max(before, point.record.moves.count) {
            guard let position = point.record.position(atPly: ply) else { continue }
            requestQuality(before: position, move: point.record.moves[ply], ply: ply + 1)
        }
    }

    /// Put an undone or redone game on the board and resume play from it.
    private func show(_ game: GameRecord, clocks: [PieceColor: Double], undone: [TakebackHistory.Point]) {
        engineCancellation?.cancel()
        engineCancellation = nil
        thinkingID += 1
        isThinking = false
        activeDrawOffer = nil
        drawOfferReply = nil
        boardMotion = nil
        cancelPremove()
        pendingMove = nil
        stopAnalysis()
        record = game
        takebacks.undone = undone
        rewindQuality(to: game.moves.count)
        loadPositionAnnotations()
        if timeControl != nil {
            remaining = clocks
            now = Date()
            turnStart = game.moves.count >= 2 && result == nil ? now : nil
            if result == nil { startClockTask() }
        }
        persistGame()
        engineMoveIfNeeded()
    }

    /// Analyze an immutable snapshot of the main line. Results never alter the source game.
    func startAnalysis(depth: Int = 4) {
        guard !competitive || result != nil else { return }
        guard !isAnalyzing else { return }
        estimatedAccuracy = nil
        playerAccuracy = [:]
        let sourceGameID = gameID
        let runID = analysisRunID + 1
        analysisRunID = runID
        let source = record
        let sourceMoves = source.moves.map(\.uci)
        let positions = (0...source.moves.count).compactMap { source.position(atPly: $0) }
        guard positions.count == source.moves.count + 1 else {
            analysisError = "Could not reconstruct every position in this game."
            return
        }
        moveAnalysis = []
        evaluationGraph = []
        analysisProgress = 0
        analysisTotal = positions.count
        analysisError = nil
        isAnalyzing = true
        let analysisEngineChoice = settings.engineChoice
        let procedure = AppChessEngine(
            limits: .fixed(depth: depth), choice: analysisEngineChoice, executablePath: settings.externalEnginePath,
            multiPV: settings.multiPVLines)
        Task {
            var decisions: [Decision?] = []
            for (index, position) in positions.enumerated() {
                guard self.analysisRunID == runID, self.gameID == sourceGameID,
                    self.record.moves.map(\.uci) == sourceMoves
                else { return }
                let decision = await Task.detached(priority: .userInitiated) {
                    procedure.decide(position)
                }.value
                if decision == nil && !position.legalMoves().isEmpty {
                    self.analysisError = "The engine could not analyze ply \(index)."
                    self.isAnalyzing = false
                    return
                }
                decisions.append(decision)
                self.analysisProgress = index + 1
            }
            guard self.analysisRunID == runID, self.gameID == sourceGameID, self.record.moves.map(\.uci) == sourceMoves
            else { return }
            let evaluations = decisions.map { $0?.evaluation }
            self.evaluationGraph = evaluations.enumerated().compactMap { ply, value in
                guard let score = MoveAnalysis.numericEvaluation(value) else { return nil }
                // Engine scores are side-to-move relative. Normalize every point to White's view.
                return EvaluationPoint(ply: ply, whiteScore: positions[ply].sideToMove == .white ? score : -score)
            }
            self.moveAnalysis = MoveAnalysis.rows(
                game: source, decisions: decisions,
                sensitivity: self.settings.analysisSensitivity)
            let centipawnEvaluations = evaluations.map { MoveAnalysis.numericEvaluation($0).map { $0 * 100 } }
            if analysisEngineChoice == .epsilon, depth == 4, let calibration = AccuracyCalibration.current {
                self.estimatedAccuracy = calibration.gameAccuracy(positionEvaluations: centipawnEvaluations)
                for side in PieceColor.allCases {
                    self.playerAccuracy[side] = calibration.playerAccuracy(
                        for: side, startingSide: positions[0].sideToMove, positionEvaluations: centipawnEvaluations)
                }
            }
            self.isAnalyzing = false
        }
    }

    func stopAnalysis() {
        analysisRunID += 1
        isAnalyzing = false
        moveAnalysis = []
        estimatedAccuracy = nil
        playerAccuracy = [:]
        evaluationGraph = []
        analysisProgress = 0
        analysisTotal = 0
        analysisError = nil
    }

    var canRequestHint: Bool { !competitive && isHumanTurn && !isConsideringDraw }

    var canOpenAnalysis: Bool {
        promotionChoices == nil && (!competitive || result != nil) && !isEngineMatchRunning && !record.moves.isEmpty
            && !isThinking && !isConsideringDraw
    }

    func requestHint() {
        guard canRequestHint else { return }
        let start = position
        let game = gameID
        let engine = engine
        Task {
            let decision = await Task.detached(priority: .userInitiated) { engine.decide(start) }.value
            guard self.gameID == game, self.position == start, self.isHumanTurn else { return }
            self.hint = decision
        }
    }

    private func executePremoveIfPossible() {
        // The reply may arrive while the player is still choosing a piece.
        if !premoves.isEmpty, promotionChoices?.isPremove == true {
            // A picker for a later move must not stall the front of the queue.
            promotionChoices = nil
        }
        if let choice = promotionChoices, choice.isPremove {
            let target = Move(from: choice.from, to: choice.to, promotion: .queen)
            if !settings.enablePremoves || !isHumanTurn
                || PremoveResolver.resolve(target, in: position, for: choice.color) == nil
            {
                cancelPremove()
            }
            return
        }
        guard let queued = premove else { return }
        selected = nil
        guard settings.enablePremoves, !isReviewing, result == nil, position.sideToMove == humanColor,
            let move = PremoveResolver.resolve(queued, in: position, for: humanColor)
        else {
            cancelPremove()
            return
        }
        premoves.removeFirst()
        if settings.confirmMove {
            pendingMove = move
        } else {
            play(move, automaticPremove: true)
        }
    }

    private func engineMoveIfNeeded() {
        guard result == nil,
            isEngineMatchRunning || (!isLocalTwoPlayer && position.sideToMove != humanColor)
        else { return }
        thinkingID += 1
        let id = thinkingID
        let start = position

        if requestReply == nil, !isEngineMatchRunning, settings.engineChoice != .neural, settings.learnOpeningMoves,
            let bookMove = LearnedOpeningBookStore.shared.bestMove(in: start)
        {
            let san = start.san(bookMove)
            let decision = Decision(
                move: bookMove,
                san: san,
                source: .book,
                summary: "Played from your locally learned opening book.",
                notes: [],
                line: san,
                evaluation: nil
            )
            guard commit(bookMove, speaker: .epsilon(decision), learnMove: false) else { return }
            recordedChoice = RecordedChoice(decision: decision, before: start, after: record.current)
            hint = nil
            afterEpsilonMove()
            return
        }

        var selectedEngine = engine
        if let matchSettings = activeEngineMatchSettings,
            let tc = timeControl,
            let left = timeLeft(start.sideToMove)
        {
            let firstColor = EngineMatchSchedule.firstEngineColor(
                gameIndex: engineMatchProgress, startsWhite: matchSettings.firstEngineStartsWhite)
            let side = start.sideToMove == firstColor ? matchSettings.firstEngine : matchSettings.secondEngine
            let budget = max(0.05, tc.engineBudget(remaining: left) / 2)
            selectedEngine = AppChessEngine(
                limits: SearchLimits(
                    maxDepth: 64, timeLimit: budget,
                    useBook: matchSettings.useOpeningBook,
                    playingStyle: settings.playingStyle,
                    eloLimit: side.choice == .epsilon ? matchSettings.eloLimit : nil),
                choice: side.choice,
                executablePath: side.executablePath,
                multiPV: 1,
                fallbackOnExternalFailure: false,
                reconsiderBookMove: matchBookWarning
            )
        } else if let tc = timeControl, let left = timeLeft(start.sideToMove) {
            selectedEngine = AppChessEngine(
                limits: SearchLimits(
                    maxDepth: 64, timeLimit: tc.engineBudget(remaining: left) / 2,
                    useBook: settings.useOpeningBook,
                    playingStyle: settings.playingStyle, eloLimit: settings.eloLimit),
                choice: settings.engineChoice,
                executablePath: settings.externalEnginePath,
                multiPV: settings.multiPVLines
            )
        }

        let nativeReply = selectedEngine.choice == .epsilon
        let timed = timeControl != nil
        let cancellation = EngineCancellationToken()
        engineCancellation = cancellation
        isThinking = true
        let finish: ReplyHandler = { [weak self] decision in
            guard let self, self.isThinking, id == self.thinkingID, self.position == start else { return }
            self.engineCancellation = nil
            self.isThinking = false
            guard let decision else {
                self.cancelPremove()
                if self.isEngineMatchRunning {
                    self.stopEngineMatch(message: "An engine failed to return a legal move.")
                }
                return
            }
            let speaker: MoveSpeaker = (nativeReply || decision.source == .neural) ? .epsilon(decision) : .external
            guard self.commit(decision.move, speaker: speaker) else { self.cancelPremove(); return }
            self.recordedChoice = RecordedChoice(decision: decision, before: start, after: self.record.current)
            self.hint = nil
            if self.isEngineMatchRunning {
                if self.result != nil {
                    self.completeEngineMatchGame()
                } else {
                    self.engineMoveIfNeeded()
                }
            } else {
                if nativeReply { self.afterEpsilonMove() } else { self.executePremoveIfPossible() }
            }
        }
        if let requestReply {
            requestReply(selectedEngine, finish)
            return
        }
        Task {
            let decision = await Task.detached(priority: .userInitiated) {
                selectedEngine.decide(start, cancellation: cancellation)
            }.value
            if !timed && !isEngineMatchRunning { try? await Task.sleep(for: .milliseconds(300)) }
            finish(decision)
        }
    }
}
