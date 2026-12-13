import Foundation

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
public enum DecisionSource: Sendable, Equatable {
    case checkmate, fork, pin, skewer, attack, defense, quiet, damageControl, stalemate, combination

    public var label: String {
        switch self {
        case .checkmate: return "Attack: checkmate"
        case .fork: return "Fork"
        case .pin: return "Pin"
        case .skewer: return "Skewer"
        case .attack: return "Attack"
        case .defense: return "Defense"
        case .quiet: return "Quiet move"
        case .damageControl: return "Damage control"
        case .stalemate: return "Draw by stalemate"
        case .combination: return "Combination"
        }
    }

    var step: ProcedureStep? {
        switch self {
        case .checkmate, .attack, .combination: return .attack
        case .fork: return .fork
        case .pin, .skewer: return .pin
        case .defense: return .defense
        case .quiet, .damageControl, .stalemate: return nil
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
}

/// Chooses moves by running the procedure: the opponent's threat first, then fork, pin,
/// attack and defense, executed with the least valuable unit and verified against the
/// opponent's best reply.
public struct ProcedureEngine: Sendable {
    /// Look-ahead used to verify the procedure's move (step 7) and to find forced mates.
    public let limits: SearchLimits

    public init(limits: SearchLimits = .play) {
        self.limits = limits
    }

    // MARK: Candidate analysis

    struct Candidate {
        let move: Move
        let mover: Piece
        let after: Position
        var captureGain = 0
        var givesCheck = false
        var mates = false
        /// The move leaves the opponent without a legal move and not in check: a draw.
        var stalemates = false
        /// What a draw is worth to the mover against the current material balance.
        var drawValue = 0
        var risk = 0
        var riskReason = ""
        var forkGain = 0
        var forkTargets: [Int] = []
        var pinValue = 0
        var pinText = ""
        var skewerGain = 0
        var skewerText = ""
        var pileOnGain = 0
        var pileOnTarget: Int?
        var threatGain = 0
        var threatTarget: Int?
        var quiet = 0
        /// Our knights, bishops, rooks and queens left with no defender after the move.
        var loosePieces = 0

        /// Expected material after the opponent's best reply (step 7).
        var net: Int { captureGain - risk }
        var lineValue: Int { pinValue + skewerGain + pileOnGain }
        var attackValue: Int { threatGain / 4 + (givesCheck ? 10 : 0) }
    }

    func analyse(_ m: Move, in p: Position) -> Candidate? {
        guard let mover = p.board[m.from] else { return nil }
        let us = mover.color
        let after = p.applying(m)
        var c = Candidate(move: m, mover: mover, after: after)

        c.captureGain = (p.capturedPiece(m)?.kind.value ?? 0)
            + (m.promotion.map { $0.value - PieceKind.pawn.value } ?? 0)
        c.givesCheck = after.isInCheck
        let opponentHasMove = after.hasLegalMove
        c.mates = c.givesCheck && !opponentHasMove
        if c.mates { return c }
        c.stalemates = !c.givesCheck && !opponentHasMove
        if c.stalemates {
            // Scored as a draw, never as the material the move would otherwise win.
            c.drawValue = -materialBalance(of: us, in: p)
            return c
        }

        (c.risk, c.riskReason) = verify(after, us: us, moved: m.to)
        c.loosePieces = loosePieces(of: us, in: after)

        c.quiet = quietScore(m, mover: mover, in: p)

        // A piece the opponent can win earns nothing for what it attacks: they take it
        // instead of answering the fork, pin, skewer or threat.
        guard after.exposure(of: m.to) == 0 else { return c }

        let fork = forkGain(in: after, forker: m.to, attacker: us)
        c.forkGain = fork.gain
        c.forkTargets = fork.targets

        let line = lineMotifs(in: after, slider: m.to, us: us)
        c.pinValue = line.pin
        c.pinText = line.pinText
        c.skewerGain = line.skewer
        c.skewerText = line.skewerText

        let reach = after.attackedSquares(from: m.to)
        let movedValue = after.board[m.to]?.kind.value ?? 0
        for pinned in pinnedPieces(in: after, by: us) where reach.contains(pinned) {
            let v = after.board[pinned]?.kind.value ?? 0
            if movedValue < v, v - movedValue > c.pileOnGain {
                c.pileOnGain = v - movedValue
                c.pileOnTarget = pinned
            }
        }

        for t in reach {
            guard let victim = after.board[t], victim.color != us, victim.kind != .king else { continue }
            let g = max(0, after.exchangeGain(at: t, by: us))
            if g > c.threatGain {
                c.threatGain = g
                c.threatTarget = t
            }
        }

        return c
    }

    /// Step 7: the worst material loss `us` faces after the opponent's best reply in `after`.
    /// A piece the move itself places en prise counts on top of anything already hanging:
    /// walking a second piece into attack is never a way to limit a loss.
    func verify(_ after: Position, us: PieceColor, moved: Int) -> (Int, String) {
        var worst = 0
        var reason = ""
        for s in 0..<64 where s != moved {
            guard let piece = after.board[s], piece.color == us, piece.kind != .king else { continue }
            let loss = after.exposure(of: s)
            if loss > worst {
                worst = loss
                reason = "the \(piece.kind.name) on \(Sq.name(s)) can be won (about \(pawns(loss)))"
            }
        }
        if let piece = after.board[moved], piece.color == us {
            let loss = after.exposure(of: moved)
            if loss > 0 {
                let own = "the \(piece.kind.name) moved to \(Sq.name(moved)) can be won (about \(pawns(loss)))"
                reason = worst > 0 ? "\(reason), and \(own)" : own
                worst += loss
            }
        }
        for reply in after.legalMoves() {
            let next = after.applying(reply)
            if next.isInCheck && !next.hasLegalMove {
                return (100_000, "it allows checkmate with \(after.san(reply))")
            }
            // Captures by the reply, including en passant (where the pawn taken is not on
            // the landing square), net of what we win back by recapturing there.
            if let victim = after.capturedPiece(reply), victim.color == us {
                let promotion = reply.promotion.map { $0.value - PieceKind.pawn.value } ?? 0
                let loss = victim.kind.value + promotion - max(0, next.exchangeGain(at: reply.to, by: us))
                if loss > worst {
                    worst = loss
                    reason = "\(after.san(reply)) wins material (about \(pawns(loss)))"
                }
            }
            let fork = forkGain(in: next, forker: reply.to, attacker: us.opposite)
            if fork.gain > worst {
                worst = fork.gain
                reason = "it allows a fork with \(after.san(reply)) (about \(pawns(fork.gain)))"
            }
        }
        return (worst, reason)
    }

    /// Material the piece on `forker` wins by attacking two targets at once in `pos`,
    /// where the victim side is to move.
    func forkGain(in pos: Position, forker: Int, attacker: PieceColor) -> (gain: Int, targets: [Int]) {
        guard let piece = pos.board[forker], piece.color == attacker else { return (0, []) }
        var gains: [Int] = []
        var targets: [Int] = []
        var hitsKing = false
        for t in pos.attackedSquares(from: forker) {
            guard let victim = pos.board[t], victim.color != attacker else { continue }
            if victim.kind == .king {
                hitsKing = true
                targets.append(t)
                continue
            }
            let defended = !pos.attackers(of: t, by: victim.color).isEmpty
            let g = defended ? max(0, victim.kind.value - piece.kind.value) : victim.kind.value
            if g > 0 {
                gains.append(g)
                targets.append(t)
            }
        }
        guard targets.count >= 2 else { return (0, []) }
        gains.sort(by: >)
        // The opponent saves the most valuable target; a check leaves the other one hanging.
        let gain = hitsKing ? (gains.first ?? 0) : (gains.count >= 2 ? gains[1] : 0)
        // A fork only works if the forking piece cannot simply be taken: if the opponent
        // can win it, they take it instead of conceding a target.
        if pos.exposure(of: forker) > 0 { return (0, []) }
        return (gain, gain > 0 ? targets : [])
    }

    /// Pins and skewers created by the slider on `s`.
    func lineMotifs(in pos: Position, slider s: Int, us: PieceColor)
        -> (pin: Int, pinText: String, skewer: Int, skewerText: String) {
        guard let piece = pos.board[s], piece.color == us, let dirs = piece.kind.slidingDirections else {
            return (0, "", 0, "")
        }
        var pin = 0, skewer = 0
        var pinText = "", skewerText = ""
        for (df, dr) in dirs {
            guard let first = Position.firstPiece(on: pos.board, from: s, df, dr),
                  let front = pos.board[first], front.color != us,
                  let second = Position.firstPiece(on: pos.board, from: first, df, dr),
                  let back = pos.board[second], back.color != us else { continue }
            if front.kind != .king, front.kind != .pawn,
               back.kind == .king || back.kind.value > front.kind.value {
                let value = back.kind == .king ? 40 : 30
                if value > pin {
                    pin = value
                    let kind = back.kind == .king ? "absolute" : "relative"
                    pinText = "pins the \(front.kind.name) on \(Sq.name(first)) to the \(back.kind.name) on \(Sq.name(second)) (\(kind) pin)"
                }
            } else if back.kind != .king, front.kind == .king || front.kind.value > piece.kind.value {
                let defended = !pos.attackers(of: second, by: back.color).isEmpty
                let g = defended ? max(0, back.kind.value - piece.kind.value) : back.kind.value
                if g > skewer {
                    skewer = g
                    skewerText = "skewers the \(front.kind.name) on \(Sq.name(first)) and the \(back.kind.name) on \(Sq.name(second))"
                }
            }
        }
        return (pin, pinText, skewer, skewerText)
    }

    /// Enemy pieces currently pinned by `us`'s sliders.
    func pinnedPieces(in pos: Position, by us: PieceColor) -> [Int] {
        var result: [Int] = []
        for s in 0..<64 {
            guard let piece = pos.board[s], piece.color == us, let dirs = piece.kind.slidingDirections else { continue }
            for (df, dr) in dirs {
                guard let first = Position.firstPiece(on: pos.board, from: s, df, dr),
                      let front = pos.board[first], front.color != us, front.kind != .king,
                      let second = Position.firstPiece(on: pos.board, from: first, df, dr),
                      let back = pos.board[second], back.color != us,
                      back.kind == .king || back.kind.value > front.kind.value else { continue }
                result.append(first)
            }
        }
        return result
    }

    /// Positional tie-breaks for quiet moves: development, centre, castling, keeping the queen back.
    func quietScore(_ m: Move, mover: Piece, in p: Position) -> Int {
        let us = mover.color
        let nonPawnMaterial = p.board.compactMap { $0 }
            .filter { $0.kind != .pawn && $0.kind != .king }
            .reduce(0) { $0 + $1.kind.value }
        let endgame = nonPawnMaterial <= 2600
        let toFile = Sq.file(m.to)
        let toRank = Sq.rank(m.to)
        let centreDistance = max(abs(2 * toFile - 7), abs(2 * toRank - 7)) // 1 (centre) ... 7 (edge)
        let homeRank = us == .white ? 0 : 7
        var score = 0
        switch mover.kind {
        case .pawn:
            if endgame {
                score += 5 * (us == .white ? toRank : 7 - toRank)
            } else if toFile == 3 || toFile == 4 {
                score += 15
            } else if toFile == 0 || toFile == 7 {
                score -= 10
            } else if toFile == 5 || toFile == 6 {
                score -= 5
            }
        case .knight, .bishop:
            if Sq.rank(m.from) == homeRank { score += 25 }
            if toRank == homeRank { score -= 20 }
            score += (7 - centreDistance) * 3
        case .rook:
            if !endgame && p.fullmoveNumber < 12 { score -= 10 }
        case .queen:
            if p.fullmoveNumber < 10 { score -= 30 }
        case .king:
            if m.isCastle {
                score += 60
            } else if endgame {
                score += (7 - centreDistance) * 4
            } else {
                score -= 40
            }
        }
        return score
    }

    /// Our material minus the opponent's, in centipawns.
    func materialBalance(of us: PieceColor, in p: Position) -> Int {
        p.board.compactMap { $0 }.reduce(0) { total, piece in
            total + (piece.color == us ? piece.kind.value : -piece.kind.value)
        }
    }

    /// Step 6: cheaper units score higher when they do the same job.
    func unitBonus(_ c: Candidate) -> Int {
        max(0, (1000 - c.mover.kind.exchangeValue) / 50)
    }

    /// Pieces of `us` other than pawns and the king that nothing defends ("loose pieces drop off").
    func loosePieces(of us: PieceColor, in pos: Position) -> Int {
        (0..<64).filter { s in
            guard let p = pos.board[s], p.color == us, p.kind != .pawn, p.kind != .king else { return false }
            return pos.attackers(of: s, by: us).isEmpty
        }.count
    }

    func score(_ c: Candidate) -> Int {
        if c.mates { return 1_000_000 }
        if c.stalemates { return c.drawValue }
        let motif = max(c.forkGain, c.lineValue, c.attackValue)
        return c.net + motif + c.quiet / 2 + unitBonus(c) - 15 * c.loosePieces
    }

    func source(of c: Candidate, currentThreat: Int) -> DecisionSource {
        if c.mates { return .checkmate }
        if c.stalemates { return .stalemate }
        if c.net >= 0 {
            if c.forkGain > 0 { return .fork }
            if c.skewerGain > 0 && c.skewerGain >= c.pinValue + c.pileOnGain { return .skewer }
            if c.lineValue > 0 { return .pin }
            if c.givesCheck || c.captureGain > 0 || c.threatGain > 0 { return .attack }
        }
        if currentThreat > 0 && c.risk < currentThreat { return .defense }
        return c.net < 0 ? .damageControl : .quiet
    }

    // MARK: Decision

    /// Runs the procedure for the side to move. Returns nil when there is no legal move.
    /// Whether the engine, playing `color`, accepts a draw offered in position `p`.
    ///
    /// It searches the position and accepts when it stands worse by half a pawn or more,
    /// or when the game is level (within a quarter pawn) after move 30. A forced mate for
    /// the engine, or any clear advantage, is never given away.
    public func acceptsDraw(in p: Position, as color: PieceColor, depth: Int = 5) -> Bool {
        guard p.hasLegalMove else { return false }
        guard let line = Searcher(timeLimit: limits.timeLimit).bestLine(p, maxDepth: min(depth, limits.maxDepth)) else {
            return false
        }
        let ours = p.sideToMove == color ? line.score : -line.score
        if ours <= -50 { return true }
        return abs(ours) <= 25 && p.fullmoveNumber > 30
    }

    public func decide(_ p: Position) -> Decision? {
        let us = p.sideToMove
        let moves = p.legalMoves()
        guard !moves.isEmpty else { return nil }

        // Step 1: what does the opponent threaten?
        let threats = p.threats(against: us)
        let currentThreat = threats.first?.loss ?? 0

        let candidates = moves.compactMap { analyse($0, in: p) }
        guard var best = candidates.first else { return nil }
        var bestScore = Int.min
        for c in candidates {
            let s = score(c)
            if s > bestScore {
                bestScore = s
                best = c
            }
        }
        // Step 7, deepened: search forced mates, then verify the procedure's move by
        // look-ahead. The search overrides it only for a mate or a clearly better line.
        var searchSource: DecisionSource?
        var lineMoves: [Move] = []
        var evaluation: Int?
        var searchedDepth = 0
        var searchedNodes = 0
        if !best.mates {
            let searcher = Searcher(timeLimit: limits.timeLimit)
            if let mate = searcher.mateByChecks(p, maxMoves: limits.mateSearchMoves),
               let c = candidates.first(where: { $0.move == mate[0] }) {
                best = c
                searchSource = .checkmate
                lineMoves = mate
                evaluation = SearchScore.mate - mate.count
            } else if let root = searcher.bestLine(p, maxDepth: limits.maxDepth) {
                let verifier = Searcher(timeLimit: nil)
                let procedure = verifier.score(of: best.move, in: p, depth: root.depth)
                lineMoves = procedure.pv
                evaluation = procedure.score
                searchedDepth = root.depth
                searchedNodes = root.nodes + verifier.nodes
                let rootMates = root.score >= SearchScore.mateThreshold
                if root.move != best.move, rootMates || root.score > procedure.score + 60,
                   let c = candidates.first(where: { $0.move == root.move }) {
                    best = c
                    searchSource = rootMates ? .checkmate : .combination
                    lineMoves = root.pv
                    evaluation = root.score
                } else if procedure.score >= SearchScore.mateThreshold {
                    searchSource = .checkmate
                }
            }
        }
        let chosenSource = searchSource ?? source(of: best, currentThreat: currentThreat)
        let decisiveStep = chosenSource.step
        let lineText = p.sanLine(lineMoves)
        let evaluationText = evaluation.map(formatEvaluation)

        func san(_ c: Candidate) -> String { p.san(c.move) }
        func top(_ list: [Candidate], by key: (Candidate) -> Int) -> Candidate? {
            list.max { key($0) < key($1) }
        }
        let safe = candidates.filter { $0.net >= 0 && !$0.stalemates }

        var notes: [StepNote] = []
        func note(_ step: ProcedureStep, _ text: String) {
            notes.append(StepNote(step: step, text: text, decisive: step == decisiveStep))
        }

        // 1. Opponent's threat
        if p.isInCheck {
            let checkers = p.kingSquare(of: us).map { p.attackers(of: $0, by: us.opposite) } ?? []
            let names = checkers.compactMap { s in p.board[s].map { "\($0.kind.name) on \(Sq.name(s))" } }
            note(.opponentThreat, "\(us.name) is in check from the \(names.joined(separator: " and ")).")
        } else if threats.isEmpty {
            note(.opponentThreat, "No immediate threat: no \(us.name) piece can be won by exchange.")
        } else {
            let list = threats.prefix(3).compactMap { t in
                p.board[t.square].map { "the \($0.kind.name) on \(Sq.name(t.square)) (about \(pawns(t.loss)))" }
            }
            note(.opponentThreat, "Under threat: \(list.joined(separator: ", ")).")
        }

        // 2. Fork
        // When the fork decided the move, describe the move actually played.
        let forkNote: Candidate? = decisiveStep == .fork
            ? best
            : top(safe.filter { $0.forkGain > 0 }, by: { $0.forkGain + $0.net })
        if let f = forkNote {
            let names = f.forkTargets.compactMap { s in f.after.board[s].map { "\($0.kind.name) on \(Sq.name(s))" } }
            note(.fork, "\(san(f)) attacks the \(names.joined(separator: " and ")), winning about \(pawns(f.forkGain)).")
        } else {
            note(.fork, "No safe fork available.")
        }

        // 3. Pin and skewer
        if let l = top(safe.filter { $0.lineValue > 0 }, by: { $0.lineValue + $0.net }) {
            if l.skewerGain > 0 && l.skewerGain >= l.pinValue + l.pileOnGain {
                note(.pin, "\(san(l)) \(l.skewerText), winning about \(pawns(l.skewerGain)).")
            } else if l.pileOnGain > 0, let t = l.pileOnTarget, let victim = l.after.board[t] {
                note(.pin, "\(san(l)) attacks the pinned \(victim.kind.name) on \(Sq.name(t)) again.")
            } else {
                note(.pin, "\(san(l)) \(l.pinText).")
            }
        } else {
            note(.pin, "No safe pin or skewer available.")
        }

        // 4. Attack: checks, captures, threats
        let attacks = safe.filter { $0.givesCheck || $0.captureGain > 0 || $0.threatGain > 0 || $0.mates }
        if searchSource != nil {
            note(.attack, "\(san(best)) leads by force to: \(lineText) (\(evaluationText ?? "")).")
        } else if let a = top(attacks, by: score) {
            var parts: [String] = []
            if a.mates { parts.append("checkmate") } else if a.givesCheck { parts.append("check") }
            if let promo = a.move.promotion {
                parts.append("promotes to a \(promo.name) (about \(pawns(promo.value - PieceKind.pawn.value)) gained)")
            }
            if a.captureGain > 0, let victim = p.capturedPiece(a.move) {
                parts.append("captures the \(victim.kind.name), net about \(pawns(a.net))")
            }
            if a.threatGain > 0, let t = a.threatTarget, let victim = a.after.board[t] {
                parts.append("threatens the \(victim.kind.name) on \(Sq.name(t))")
            }
            note(.attack, "\(san(a)): \(parts.joined(separator: "; ")).")
        } else {
            note(.attack, "No safe check, capture or threat.")
        }

        // 5. Defense
        if currentThreat == 0 && !p.isInCheck {
            note(.defense, "Nothing to defend.")
        } else if let d = top(candidates.filter { !$0.stalemates && ($0.risk < max(currentThreat, 1) || p.isInCheck) }, by: score) {
            note(.defense, "\(san(d)) \(defenseKind(d, threats: threats, in: p)).")
        } else if let threatened = threats.first?.square, let piece = p.board[threatened],
                  let escape = top(candidates.filter { $0.move.from == threatened }, by: score),
                  !escape.riskReason.isEmpty {
            note(.defense, "No move saves all the material. Moving the \(piece.kind.name) from \(Sq.name(threatened)) fails: after \(san(escape)), \(escape.riskReason).")
        } else {
            note(.defense, "No move saves all the material; limiting the loss.")
        }

        // 6. Least valuable unit
        let sameJob = candidates.filter {
            $0.move.to == best.move.to && $0.move.from != best.move.from
                && $0.mover.kind.exchangeValue > best.mover.kind.exchangeValue
        }
        if let alt = sameJob.first {
            note(.leastValuableUnit, "Played with the \(best.mover.kind.name), not the \(alt.mover.kind.name), which could reach \(Sq.name(best.move.to)) too.")
        } else {
            note(.leastValuableUnit, "Executed with the \(best.mover.kind.name). Order of preference: pawn, pieces, queen.")
        }

        // 7. Verification
        if best.mates {
            note(.verification, "\(san(best)) is checkmate; no reply exists.")
        } else if searchSource == .checkmate {
            note(.verification, "Forced mate found by search: \(lineText).")
        } else if searchedDepth > 0 {
            let oneMove = best.risk == 0
                ? "the opponent cannot win material, fork or mate in one"
                : "the worst case one move ahead is that \(best.riskReason)"
            note(.verification, "After \(san(best)), \(oneMove). Searched \(searchedDepth) plies (\(searchedNodes) positions); expected line \(lineText), evaluation \(evaluationText ?? "0.0").")
        } else if best.risk == 0 {
            note(.verification, "After \(san(best)), the opponent cannot win material, fork or mate in one.")
        } else {
            note(.verification, "After \(san(best)), the worst case is that \(best.riskReason).")
        }

        var summary = summaryText(best, source: chosenSource, in: p)
        if searchSource == .checkmate, let e = evaluationText, lineMoves.count > 1 {
            summary = "\(san(best)) forces \(e): \(lineText)."
        } else if searchSource == .combination {
            summary = "\(san(best)) wins by force (\(evaluationText ?? "")): \(lineText)."
        }
        return Decision(move: best.move, san: san(best), source: chosenSource, summary: summary, notes: notes,
                        line: lineText, evaluation: evaluationText)
    }

    private func defenseKind(_ c: Candidate, threats: [(square: Int, loss: Int)], in p: Position) -> String {
        let us = c.mover.color
        guard let threatened = threats.first?.square ?? p.kingSquare(of: us) else { return "defends" }
        let attackersBefore = p.attackers(of: threatened, by: us.opposite)
        if c.givesCheck || c.threatGain > (threats.first?.loss ?? 0) {
            return "counters with a bigger threat"
        }
        if attackersBefore.contains(c.move.to) && p.capturedPiece(c.move) != nil {
            return "captures the attacker"
        }
        if c.move.from == threatened {
            return "moves the threatened \(c.mover.kind.name) to safety"
        }
        if c.after.attackers(of: threatened, by: us.opposite).count < attackersBefore.count {
            return "interposes on the line of attack"
        }
        return "defends the \(p.board[threatened]?.kind.name ?? "piece") on \(Sq.name(threatened))"
    }

    private func summaryText(_ c: Candidate, source: DecisionSource, in p: Position) -> String {
        let move = p.san(c.move)
        switch source {
        case .checkmate:
            return "\(move) is checkmate."
        case .fork:
            return "\(move) forks two targets and should win about \(pawns(c.forkGain))."
        case .pin:
            return c.pileOnGain > 0 ? "\(move) piles on a pinned piece." : "\(move) \(c.pinText)."
        case .skewer:
            return "\(move) \(c.skewerText)."
        case .attack:
            if c.captureGain > 0 { return "\(move) wins material: net about \(pawns(c.net))." }
            if c.givesCheck { return "\(move) gives a safe check." }
            return "\(move) creates a threat."
        case .defense:
            return "\(move) meets the opponent's threat."
        case .quiet:
            return "No tactic found; \(move) improves the position safely."
        case .damageControl:
            return "Every move loses something; \(move) loses the least."
        case .stalemate:
            return "\(move) stalemates the opponent: the game is drawn."
        case .combination:
            return "\(move) starts a combination found by search."
        }
    }
}

/// Formats a search score for the mover: "+1.4", "-0.3" or "mate in 3".
func formatEvaluation(_ score: Int) -> String {
    if score >= SearchScore.mateThreshold {
        let moves = (SearchScore.mate - score + 1) / 2
        return "mate in \(moves)"
    }
    if score <= -SearchScore.mateThreshold {
        let moves = (SearchScore.mate + score + 1) / 2
        return "mated in \(moves)"
    }
    return String(format: "%+.1f", Double(score) / 100)
}

/// Formats centipawns as pawns, for example 300 → "3 pawns".
func pawns(_ centipawns: Int) -> String {
    let value = Double(centipawns) / 100
    let text = value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    return value == 1 ? "1 pawn" : "\(text) pawns"
}
