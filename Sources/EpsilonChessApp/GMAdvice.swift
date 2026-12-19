#if os(macOS)
import ChessCore
import Foundation

/// A snapshot deliberately has no PGN, player, annotation or external engine fields.
struct GMPosition: Sendable {
    let board: Position
    let ply: Int
    let recent: [String]

    @MainActor init(_ model: GameModel) {
        board = model.position
        ply = model.reviewPly ?? model.record.moves.count
        recent = Array(model.record.moves.prefix(ply).suffix(8).map(\.uci))
    }

    var label: String { "Ply \(ply) · \(board.sideToMove.name) to move" }

    func evidence() async -> GMFacts {
        let engine = ProcedureEngine(limits: SearchLimits(maxDepth: 5, timeLimit: 0.35))
        guard board.hasLegalMove, let decision = engine.decide(board) else {
            return GMFacts(snapshot: self, line: [], score: nil,
                           explanation: board.positionExplanation ?? "There are no legal moves to recommend.")
        }
        var game = GameRecord(start: board)
        for token in decision.line.split(separator: " ") {
            let position = game.current
            guard let move = position.legalMoves().first(where: { position.san($0) == token }),
                  game.play(move) else { break }
        }
        let line = game.moves.first == decision.move ? game.moves : [decision.move]
        let explanation = [decision.summary, decision.notes.first(where: { $0.decisive })?.text,
                           board.positionExplanation].compactMap { $0 }.joined(separator: " ")
        return GMFacts(snapshot: self, line: line.map(\.uci), score: decision.evaluation,
                       explanation: explanation)
    }
}

struct GMReference: Identifiable, Sendable {
    let id = UUID()
    let label: String
    let board: Position
    let squares: Set<Int>
}

enum GMBlock {
    case idea(String)
    case references([GMReference])
    case withheld
}

struct GMFacts: Sendable {
    let snapshot: GMPosition
    let line: [String]
    let score: String?
    let explanation: String

    let engineReferences: [GMReference]

    init(snapshot: GMPosition, line: [String], score: String?, explanation: String) {
        self.snapshot = snapshot
        self.score = score
        self.explanation = explanation
        engineReferences = Self.references(for: line, from: snapshot.board)
        self.line = engineReferences.isEmpty ? [] : line
    }

    // Build the preview boards and identities once for this evidence snapshot.
    private static func references(for line: [String], from board: Position) -> [GMReference] {
        guard board.hasLegalMove, let verified = CoachEvidence(position: board, continuation: line)
        else { return [] }
        var game = GameRecord(start: board)
        var refs = [GMReference]()
        for (uci, san) in zip(verified.uci, verified.san) {
            let before = game.current
            guard let move = before.legalMoves().first(where: { $0.uci == uci }), game.play(move)
            else { return [] }
            refs.append(GMReference(label: san, board: before, squares: [move.from, move.to]))
        }
        return refs
    }

    static let instructions = """
    Select the most useful coaching records to answer the question using only the supplied evidence.
    Return up to four records, one per line. Use these exact formats without prose or Markdown:
    IDEA PLAN for the Procedure rationale
    IDEA WHITE or IDEA BLACK for that side's strengths and threats
    IDEA UNCERTAIN when the facts cannot establish the answer or a presumed mistake
    LINE followed by the supplied Engine UCI sequence or a nonempty prefix of it
    SQUARE followed by a square touched by the engine line to inspect
    """

    func prompt(_ question: String) -> String {
        let board = snapshot.board
        return """
        FEN \(board.fen)
        \(snapshot.label)
        Recent UCI \(snapshot.recent.joined(separator: " "))
        Legal UCI \(board.legalMoves().map(\.uci).joined(separator: " "))
        Engine UCI \(line.joined(separator: " ")) · score for side to move \(score ?? "unknown")
        Procedure \(explanation)
        Question \(question)
        """
    }

    /// Validate complete records before publishing anything, including partial streams.
    func check(_ record: String) -> GMBlock {
        let parts = record.split(separator: " ").map(String.init)
        let board = snapshot.board
        switch parts.first {
        case "LINE":
            let moves = Array(parts.dropFirst())
            guard !moves.isEmpty, moves.count <= 12, line.starts(with: moves) else { return .withheld }
            return .references(Array(engineReferences.prefix(moves.count)))
        case "SQUARE":
            guard parts.count == 2, let square = Sq.parse(parts[1]),
                  line.contains(where: { $0.prefix(2) == parts[1] || $0.dropFirst(2).prefix(2) == parts[1] })
            else { return .withheld }
            return .references([GMReference(label: Sq.name(square), board: board, squares: [square])])
        case "IDEA":
            // The model selects a topic. Only local text is rendered.
            switch record {
            case "IDEA PLAN": return .idea(explanation)
            case "IDEA WHITE", "IDEA BLACK":
                guard let reading = board.reading else { return .withheld }
                let side: PieceColor = record == "IDEA WHITE" ? .white : .black
                return .idea(Reasoning(side: side).outlook(reading))
            case "IDEA UNCERTAIN": return .idea("I can’t establish that from this position alone.")
            default: return .withheld
            }
        default: return .withheld
        }
    }
}
#endif
