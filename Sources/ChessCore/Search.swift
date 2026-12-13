import Foundation

/// How far the look-ahead search may go for one decision.
public struct SearchLimits: Sendable {
    /// Deepest full-width iteration, in plies. Checks extend a line by one ply.
    public var maxDepth: Int
    /// Wall-clock budget in seconds for the main search, or nil for a fixed-depth search.
    public var timeLimit: Double?
    /// Longest forced mate, in moves, that the checks-only mate search looks for.
    public var mateSearchMoves: Int

    public init(maxDepth: Int, timeLimit: Double?, mateSearchMoves: Int = 3) {
        self.maxDepth = maxDepth
        self.timeLimit = timeLimit
        self.mateSearchMoves = mateSearchMoves
    }

    /// For play: deepens until the time is used, up to 8 plies.
    public static let play = SearchLimits(maxDepth: 8, timeLimit: 1.5, mateSearchMoves: 3)
    /// For tests and analysis: a fixed depth, so results do not depend on machine speed.
    public static func fixed(depth: Int, mateSearchMoves: Int = 3) -> SearchLimits {
        SearchLimits(maxDepth: depth, timeLimit: nil, mateSearchMoves: mateSearchMoves)
    }
}

/// The result of a search from the root position.
public struct SearchLine: Sendable {
    public let move: Move
    /// Centipawns from the point of view of the side to move at the root.
    public let score: Int
    /// The principal variation, starting with `move`.
    public let pv: [Move]
    /// Depth of the last completed iteration, in plies.
    public let depth: Int
    public let nodes: Int

    /// Moves until mate when the root side mates by force; negative when it is mated.
    public var mateIn: Int? {
        guard abs(score) >= SearchScore.mateThreshold else { return nil }
        let plies = SearchScore.mate - abs(score)
        let moves = (plies + 1) / 2
        return score > 0 ? moves : -moves
    }
}

enum SearchScore {
    static let mate = 1_000_000
    static let mateThreshold = mate - 1_000
    static let infinity = mate + 1
}

/// Alpha-beta search with iterative deepening, check extensions, quiescence on captures,
/// and a checks-only search for forced mates. One instance serves one decision.
final class Searcher {
    private let deadline: Date?
    private(set) var nodes = 0
    private(set) var stopped = false
    private var killers = [[Move?]](repeating: [nil, nil], count: 128)

    init(timeLimit: Double?) {
        deadline = timeLimit.map { Date().addingTimeInterval($0) }
    }

    private func outOfTime() -> Bool {
        if stopped { return true }
        if nodes & 1023 == 0, let deadline, Date() >= deadline { stopped = true }
        return stopped
    }

    // MARK: Evaluation

    /// Material plus simple positional terms, from the side to move's point of view.
    static func evaluate(_ p: Position) -> Int {
        var nonPawn = 0
        for s in 0..<64 {
            if let piece = p.board[s], piece.kind != .pawn, piece.kind != .king { nonPawn += piece.kind.value }
        }
        let endgame = nonPawn <= 2600
        var white = 0
        for s in 0..<64 {
            guard let piece = p.board[s] else { continue }
            let file = Sq.file(s)
            let rank = Sq.rank(s)
            let relativeRank = piece.color == .white ? rank : 7 - rank
            let centre = 7 - max(abs(2 * file - 7), abs(2 * rank - 7)) // 0 (edge) ... 6 (centre)
            var v = piece.kind.value
            switch piece.kind {
            case .pawn:
                v += relativeRank * (endgame ? 12 : 4)
                if !endgame && (file == 3 || file == 4) { v += relativeRank * 3 }
            case .knight:
                v += centre * 5 - (relativeRank == 0 ? 10 : 0)
            case .bishop:
                v += centre * 3 - (relativeRank == 0 ? 10 : 0)
            case .rook:
                v += relativeRank == 6 ? 15 : 0
            case .queen:
                v += centre
            case .king:
                if endgame {
                    v += centre * 6
                } else {
                    v += (relativeRank == 0 && (file <= 2 || file >= 6)) ? 20 : -centre * 4
                }
            }
            white += piece.color == .white ? v : -v
        }
        return p.sideToMove == .white ? white : -white
    }

    // MARK: Move ordering

    private func ordered(_ moves: [Move], in p: Position, ply: Int, first: Move?) -> [Move] {
        let killerMoves = ply < killers.count ? killers[ply] : [nil, nil]
        return moves.map { m -> (Move, Int) in
            var key = 0
            if m == first {
                key = 1_000_000
            } else if let victim = p.capturedPiece(m) {
                key = 100_000 + victim.kind.value * 10 - (p.board[m.from]?.kind.value ?? 0) / 10
            } else if let promo = m.promotion {
                key = 90_000 + promo.value
            } else if killerMoves.contains(m) {
                key = 80_000
            }
            return (m, key)
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    private func storeKiller(_ m: Move, ply: Int) {
        guard ply < killers.count, killers[ply][0] != m else { return }
        killers[ply][1] = killers[ply][0]
        killers[ply][0] = m
    }

    // MARK: Alpha-beta

    /// Negamax alpha-beta. Returns the score from the side to move's point of view and fills `pv`.
    func search(_ p: Position, depth: Int, alpha: Int, beta: Int, ply: Int, pv: inout [Move]) -> Int {
        pv.removeAll(keepingCapacity: true)
        nodes += 1
        if outOfTime() { return 0 }
        if p.halfmoveClock >= 100 { return 0 }

        let inCheck = p.isInCheck
        let depth = inCheck && ply < 32 ? depth + 1 : depth
        if depth <= 0 { return quiescence(p, alpha: alpha, beta: beta, ply: ply) }

        let us = p.sideToMove
        var alpha = alpha
        var best = -SearchScore.infinity
        var legal = 0
        var childPV: [Move] = []
        for m in ordered(p.pseudoLegalMoves(), in: p, ply: ply, first: nil) {
            let child = p.applying(m)
            if child.inCheck(us) { continue }
            legal += 1
            let score = -search(child, depth: depth - 1, alpha: -beta, beta: -alpha, ply: ply + 1, pv: &childPV)
            if stopped { return 0 }
            if score > best {
                best = score
                if score > alpha {
                    alpha = score
                    pv = [m] + childPV
                    if score >= beta {
                        if p.capturedPiece(m) == nil { storeKiller(m, ply: ply) }
                        return score
                    }
                }
            }
        }
        if legal == 0 { return inCheck ? -(SearchScore.mate - ply) : 0 }
        return best
    }

    /// Resolves captures (and check evasions) so the search never stops mid-exchange.
    func quiescence(_ p: Position, alpha: Int, beta: Int, ply: Int) -> Int {
        nodes += 1
        if outOfTime() { return 0 }
        let us = p.sideToMove
        var alpha = alpha

        if p.isInCheck && ply < 64 {
            var legal = 0
            var best = -SearchScore.infinity
            for m in ordered(p.pseudoLegalMoves(), in: p, ply: ply, first: nil) {
                let child = p.applying(m)
                if child.inCheck(us) { continue }
                legal += 1
                let score = -quiescence(child, alpha: -beta, beta: -alpha, ply: ply + 1)
                if stopped { return 0 }
                if score > best {
                    best = score
                    if score > alpha {
                        alpha = score
                        if score >= beta { return score }
                    }
                }
            }
            return legal == 0 ? -(SearchScore.mate - ply) : best
        }

        let standPat = Searcher.evaluate(p)
        if standPat >= beta { return standPat }
        alpha = max(alpha, standPat)

        let tactical = p.pseudoLegalMoves().filter { p.capturedPiece($0) != nil || $0.promotion == .queen }
        for m in ordered(tactical, in: p, ply: ply, first: nil) {
            let gain = (p.capturedPiece(m)?.kind.value ?? 0) + (m.promotion == .queen ? 800 : 0)
            if standPat + gain + 200 < alpha { continue } // delta pruning: cannot raise alpha
            let child = p.applying(m)
            if child.inCheck(us) { continue }
            let score = -quiescence(child, alpha: -beta, beta: -alpha, ply: ply + 1)
            if stopped { return 0 }
            if score >= beta { return score }
            if score > alpha { alpha = score }
        }
        return alpha
    }

    // MARK: Root

    /// Iterative deepening from the root. Returns the last fully completed iteration.
    func bestLine(_ p: Position, maxDepth: Int) -> SearchLine? {
        let us = p.sideToMove
        var rootMoves = p.legalMoves()
        guard !rootMoves.isEmpty else { return nil }
        var result: SearchLine?
        var childPV: [Move] = []

        for depth in 1...max(1, maxDepth) {
            var alpha = -SearchScore.infinity
            var bestMove: Move?
            var bestPV: [Move] = []
            var scores: [Move: Int] = [:]
            for m in rootMoves {
                let child = p.applying(m)
                guard !child.inCheck(us) else { continue }
                let score = -search(child, depth: depth - 1, alpha: -SearchScore.infinity, beta: -alpha, ply: 1, pv: &childPV)
                if stopped { break }
                scores[m] = score
                if score > alpha {
                    alpha = score
                    bestMove = m
                    bestPV = [m] + childPV
                }
            }
            if stopped { break }
            guard let move = bestMove else { break }
            result = SearchLine(move: move, score: alpha, pv: bestPV, depth: depth, nodes: nodes)
            // Search the best move first next time; the rest in order of this iteration's bounds.
            rootMoves.sort { (scores[$0] ?? Int.min) > (scores[$1] ?? Int.min) }
            if abs(alpha) >= SearchScore.mateThreshold { break } // a forced mate needs no deeper look
        }
        return result
    }

    /// Exact score of one root move at a given depth, from the root side's point of view.
    func score(of move: Move, in p: Position, depth: Int) -> (score: Int, pv: [Move]) {
        var childPV: [Move] = []
        let child = p.applying(move)
        let score = -search(child, depth: depth - 1, alpha: -SearchScore.infinity, beta: SearchScore.infinity, ply: 1, pv: &childPV)
        return (score, [move] + childPV)
    }

    // MARK: Mate search

    /// The shortest forced mate within `maxMoves` moves in which every attacking move is a check.
    func mateByChecks(_ p: Position, maxMoves: Int) -> [Move]? {
        guard maxMoves >= 1 else { return nil }
        for n in 1...maxMoves {
            if let line = attack(p, movesLeft: n) { return line }
            if stopped { return nil }
        }
        return nil
    }

    private func attack(_ p: Position, movesLeft: Int) -> [Move]? {
        nodes += 1
        if outOfTime() { return nil }
        let us = p.sideToMove
        for m in ordered(p.pseudoLegalMoves(), in: p, ply: 0, first: nil) {
            let child = p.applying(m)
            guard !child.inCheck(us), child.isInCheck else { continue }
            if !child.hasLegalMove { return [m] }
            if movesLeft > 1, let rest = defend(child, movesLeft: movesLeft - 1) { return [m] + rest }
            if stopped { return nil }
        }
        return nil
    }

    /// Every defence must still lose; returns the longest-resisting line.
    private func defend(_ p: Position, movesLeft: Int) -> [Move]? {
        var longest: [Move]?
        for reply in p.legalMoves() {
            guard let rest = attack(p.applying(reply), movesLeft: movesLeft) else { return nil }
            if longest == nil || rest.count + 1 > longest!.count { longest = [reply] + rest }
        }
        return longest
    }
}

extension Position {
    /// A line of moves in standard algebraic notation, for example "Qg8+ Rxg8 Nf7#".
    public func sanLine(_ moves: [Move]) -> String {
        var position = self
        var parts: [String] = []
        for m in moves {
            guard position.legalMoves().contains(m) else { break }
            parts.append(position.san(m))
            position = position.applying(m)
        }
        return parts.joined(separator: " ")
    }
}
