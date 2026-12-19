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
        let verified = CoachEvidence(position: board, continuation: line.map(\.uci))
        let explanation = [decision.summary, decision.notes.first(where: { $0.decisive })?.text,
                           board.positionExplanation].compactMap { $0 }.joined(separator: " ")
        return GMFacts(snapshot: self, line: verified?.uci ?? [], score: decision.evaluation,
                       explanation: explanation)
    }
}

struct GMReference: Identifiable {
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

    static let instructions = """
    You are a chess teacher. Answer the question briefly from the supplied local evidence only.
    Admit uncertainty. Never assume a mistake, forced outcome or threat. Use plain English.
    Output one record per line, no Markdown. Allowed records:
    IDEA followed by one short strategic sentence without numbers, notation or named moves.
    LINE followed by space-separated UCI moves starting at the supplied FEN, preferably the engine line.
    SQUARE followed by one square such as e4 to inspect. Never describe a move in prose.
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
            guard board.hasLegalMove, moves.count <= 12, let verified = CoachEvidence(position: board, continuation: moves)
            else { return .withheld }
            var game = GameRecord(start: board)
            var refs = [GMReference]()
            for (uci, san) in zip(verified.uci, verified.san) {
                let before = game.current
                guard let move = before.legalMoves().first(where: { $0.uci == uci }), game.play(move)
                else { return .withheld }
                refs.append(GMReference(label: san, board: before, squares: [move.from, move.to]))
            }
            return .references(refs)
        case "SQUARE":
            guard parts.count == 2, let square = Sq.parse(parts[1]) else { return .withheld }
            return .references([GMReference(label: Sq.name(square), board: board, squares: [square])])
        case "IDEA":
            let idea = parts.dropFirst().joined(separator: " ")
            guard !idea.isEmpty, idea.count <= 320,
                  idea.range(of: #"[^a-zA-Z ,.!?':]|\b(castl\w*|mate\w*|checkmate\w*|forced|wins?|loses?|one|two|three|four|five|six|seven|eight)\b"#,
                             options: [.regularExpression, .caseInsensitive]) == nil else { return .withheld }
            return .idea(idea)
        default: return .withheld
        }
    }
}
#endif
