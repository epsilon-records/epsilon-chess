/// Guided lines have one specific objective and scripted replies. They are
/// independent of the live game, its clocks and its saved record.
public struct PracticeLesson: Identifiable, Sendable {
    public let id: String
    public let endgame: Bool
    public let fen: String
    public let line: [String]
    public let objective: String
    public let hint: String
    public let explanation: String

    public static let catalog: [PracticeLesson] = [
        .init(
            id: "Fork", endgame: false, fen: "4k3/7r/8/3N4/8/8/8/4K3 w - - 0 1",
            line: ["d5f6", "e8f7", "f6h7"], objective: "Fork the king and rook, then take the rook.",
            hint: "Look for a knight check on the sixth rank.",
            explanation:
                "Nf6+ attacks e8 and h7. Trading the last rook leaves only a knight against the king, saving a draw."),
        .init(
            id: "Pin", endgame: false, fen: "4k3/8/2n5/8/8/8/8/5BK1 w - - 0 1",
            line: ["f1b5"], objective: "Pin the knight to its king.",
            hint: "Find the diagonal through c6 and e8.",
            explanation: "Bb5 pins the knight. Moving it would expose the king to check."),
        .init(
            id: "Skewer", endgame: false, fen: "8/4k2q/8/8/8/8/8/R5K1 w - - 0 1",
            line: ["a1a7", "e7f6", "a7h7"], objective: "Check along the seventh rank and win the queen.",
            hint: "Lift the rook onto the king’s rank.",
            explanation: "Ra7+ forces the king off the line. The rook can then take the queen on h7."),
        .init(
            id: "Discovery", endgame: false, fen: "4k3/1q6/8/8/4N3/8/8/4R1K1 w - - 0 1",
            line: ["e4c5", "e8d8", "c5b7"], objective: "Uncover a rook check and attack the queen with the knight.",
            hint: "Move the knight to the c-file.",
            explanation:
                "Nc5+ clears the e-file for the rook and attacks b7. White takes the queen after the king moves."),
        .init(
            id: "Back rank", endgame: false, fen: "6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1",
            line: ["a1a8"], objective: "Mate in one on the back rank.",
            hint: "The pawns block every escape to the seventh rank.",
            explanation: "Ra8 gives check along the rank. Black’s own pawns block the king’s exits."),
        .init(
            id: "Combination", endgame: false, fen: "5r1k/6pp/7N/8/2Q5/8/8/6K1 w - - 0 1",
            line: ["c4g8", "f8g8", "h6f7"], objective: "Force a smothered mate in two.",
            hint: "Offer the queen on a square guarded by the knight.",
            explanation: "Qg8+ forces the rook onto g8. The king is boxed in by its own pieces and Nf7 delivers mate."),
        .init(
            id: "Rook mate", endgame: true, fen: "7k/8/6K1/8/8/8/8/R7 w - - 0 1",
            line: ["a1a8"], objective: "Mate in one with the rook.",
            hint: "The king already controls g7 and h7.",
            explanation: "Ra8 cuts off the eighth rank while the white king covers the escape squares."),
        .init(
            id: "Promotion", endgame: true, fen: "8/8/3KP3/8/8/8/8/7k w - - 0 1",
            line: ["e6e7", "h1g2", "e7e8q"], objective: "Advance the passed pawn and promote to a queen.",
            hint: "Count how many moves each side needs to reach e8.",
            explanation:
                "The king is outside the pawn’s square. Two pushes give White a queen before Black can intervene."),
        .init(
            id: "Opposition", endgame: true, fen: "4k3/8/8/4K3/4P3/8/8/8 w - - 0 1",
            line: ["e5e6", "e8d8", "e6f7"], objective: "Take the opposition, then outflank the king toward the right.",
            hint: "Leave one empty square between the kings.",
            explanation:
                "Ke6 forces Black sideways. After Kd8, Kf7 controls the promotion square and clears the e-file."),
        .init(
            id: "Queen mate", endgame: true, fen: "8/8/8/8/8/6k1/5q2/7K b - - 0 1",
            line: ["f2g2"], objective: "As Black, mate in one with the queen on a protected square.",
            hint: "The black king protects g2.",
            explanation: "Qg2 covers both exits and checks h1. The king on g3 protects the queen."),
    ]
}

public struct PracticeProgress: Codable, Equatable, Sendable {
    public fileprivate(set) var ply = 0
    public fileprivate(set) var attempts = 0
    public fileprivate(set) var correct = 0
    public init() {}

    public var accuracy: Int? {
        attempts == 0 ? nil : Int((100 * Double(correct) / Double(attempts)).rounded())
    }
}

public struct PracticeSession {
    public let lesson: PracticeLesson
    private let positions: [Position]
    public var position: Position { positions[progress.ply] }
    public private(set) var progress: PracticeProgress
    public var solved: Bool { progress.ply == lesson.line.count }

    public init?(_ lesson: PracticeLesson, progress: PracticeProgress = PracticeProgress()) {
        guard let start = Position(fen: lesson.fen),
            case .success(let validated) = PositionDraft(start).validate(),
            lesson.line.count % 2 == 1, (0...lesson.line.count).contains(progress.ply),
            progress.ply.isMultiple(of: 2) || progress.ply == lesson.line.count,
            progress.correct == (progress.ply + 1) / 2, progress.correct <= progress.attempts,
            progress.attempts < Int.max
        else { return nil }
        var replay = GameRecord(start: validated)
        var snapshots = [validated]
        // Check the whole line, including replies, before presenting a puzzle.
        for uci in lesson.line {
            guard let move = replay.current.legalMoves().first(where: { $0.uci == uci }),
                replay.play(move)
            else { return nil }
            snapshots.append(replay.current)
        }
        self.lesson = lesson
        self.progress = progress
        positions = snapshots
    }

    public enum Outcome: Equatable { case illegal, retry, reply(String), complete }

    public mutating func submit(_ move: Move) -> Outcome {
        guard !solved, progress.attempts < Int.max,
            position.legalMoves().contains(move)
        else { return .illegal }
        progress.attempts += 1
        guard move.uci == lesson.line[progress.ply] else { return .retry }
        var ply = progress.ply + 1
        var outcome = Outcome.complete
        if ply < lesson.line.count {
            guard let reply = positions[ply].legalMoves().first(where: { $0.uci == lesson.line[ply] }) else {
                return .illegal
            }
            outcome = .reply(positions[ply].san(reply))
            ply += 1
        }
        progress.ply = ply
        progress.correct += 1
        return outcome
    }
}
