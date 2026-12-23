#if os(macOS)
import ChessCore
import Foundation

/// A snapshot deliberately has no PGN, player, annotation or external engine fields.
struct GMPosition: Sendable {
    let board: Position
    let ply: Int
    let perspective: PieceColor

    @MainActor init(_ model: GameModel) {
        board = model.position
        perspective = model.reasoningSide
        ply = model.reviewPly ?? model.record.moves.count
    }

    var label: String { "Ply \(ply) · \(board.sideToMove.name) to move" }

    func evidence() async -> GMFacts {
        let engine = ProcedureEngine(limits: SearchLimits(maxDepth: 5, timeLimit: 0.35))
        guard board.hasLegalMove, let decision = engine.decide(board) else {
            return GMFacts(
                snapshot: self, line: [], score: nil,
                explanation: "There are no legal moves to recommend.")
        }
        var game = GameRecord(start: board)
        for token in decision.line.split(separator: " ") {
            let position = game.current
            guard let move = position.legalMoves().first(where: { position.san($0) == token }),
                game.play(move)
            else { break }
        }
        let line = game.moves.first == decision.move ? game.moves : [decision.move]
        let explanation = [decision.summary, decision.notes.first(where: { $0.decisive })?.text]
            .compactMap { $0 }.joined(separator: " ")
        return GMFacts(
            snapshot: self, line: line.map(\.uci), score: decision.evaluation,
            explanation: explanation)
    }
}

struct GMReference: Identifiable, Sendable {
    let id = UUID()
    let label: String
    let board: Position
    let squares: Set<Int>
}

struct GMFacts: Sendable {
    let snapshot: GMPosition
    let line: [String]
    let score: String?
    let explanation: String

    let engineReferences: [GMReference]

    init(snapshot: GMPosition, line: [String], score: String?, explanation: String) {
        self.snapshot = snapshot
        let reasoning = Reasoning(side: snapshot.perspective)
        self.score = reasoning.search(score, mover: snapshot.board.sideToMove)
        let trace = reasoning.trace(explanation, mover: snapshot.board.sideToMove)
        // The static reading is White-relative, independent of the search mover.
        if let reading = snapshot.board.reading {
            self.explanation = [trace, reasoning.outlook(reading), reasoning.scores(reading)].joined(separator: " ")
        } else {
            self.explanation = trace
        }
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
}
#endif
