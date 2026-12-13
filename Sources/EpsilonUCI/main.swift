import ChessCore
import Foundation

// A minimal UCI front end for the Epsilon Chess engine, so it can play other engines
// (fastchess, cutechess-cli) and be rated. Supports: uci, isready, ucinewgame,
// position [startpos | fen …] [moves …], go [wtime btime winc binc movestogo movetime depth], quit.

setvbuf(stdout, nil, _IOLBF, 0)

func send(_ line: String) {
    print(line)
    fflush(stdout)
}

var position = Position.start

/// Sets the position from a UCI `position` command.
func setPosition(_ tokens: [String]) {
    var rest = tokens.dropFirst()  // "position"
    var p: Position?
    if rest.first == "startpos" {
        p = .start
        rest = rest.dropFirst()
    } else if rest.first == "fen" {
        rest = rest.dropFirst()
        let fenFields = rest.prefix { $0 != "moves" }
        p = Position(fen: fenFields.joined(separator: " "))
        rest = rest.dropFirst(fenFields.count)
    }
    guard var current = p else { return }
    if rest.first == "moves" {
        for uci in rest.dropFirst() {
            guard let move = current.legalMoves().first(where: { $0.uci == uci }) else { break }
            current = current.applying(move)
        }
    }
    position = current
}

/// Seconds to spend on this move: a share of the remaining clock plus most of the increment,
/// kept well inside the clock. Fixed-time and fixed-depth searches use what they are given.
func budget(_ tokens: [String]) -> SearchLimits {
    func value(_ key: String) -> Double? {
        guard let i = tokens.firstIndex(of: key), i + 1 < tokens.count else { return nil }
        return Double(tokens[i + 1])
    }
    if let depth = value("depth") {
        return .fixed(depth: max(1, Int(depth)))
    }
    if let movetime = value("movetime") {
        return SearchLimits(maxDepth: 64, timeLimit: max(0.01, movetime / 1000 * 0.9))
    }
    let white = position.sideToMove == .white
    guard let clock = value(white ? "wtime" : "btime") else {
        return SearchLimits(maxDepth: 64, timeLimit: 1.0)
    }
    let increment = value(white ? "winc" : "binc") ?? 0
    let movesToGo = value("movestogo") ?? 30
    // decide() can spend about twice its budget (search, then a re-score of the procedure's move),
    // so the budget is halved.
    var seconds = (clock / max(movesToGo, 2) + increment * 0.75) / 1000 / 2
    seconds = min(seconds, clock / 1000 / 6)
    return SearchLimits(maxDepth: 64, timeLimit: max(0.005, seconds))
}

func go(_ tokens: [String]) {
    let engine = ProcedureEngine(limits: budget(tokens))
    guard let decision = engine.decide(position) else {
        send("bestmove 0000")
        return
    }
    var info = "info string \(decision.source.label)"
    if let evaluation = decision.evaluation { info += " eval \(evaluation)" }
    if !decision.line.isEmpty { info += " line \(decision.line)" }
    send(info)
    send("bestmove \(decision.move.uci)")
}

while let line = readLine() {
    let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    guard let command = tokens.first else { continue }
    switch command {
    case "uci":
        send("id name Epsilon Chess")
        send("id author Epsilon Records")
        send("uciok")
    case "isready":
        send("readyok")
    case "ucinewgame":
        position = .start
    case "position":
        setPosition(tokens)
    case "go":
        go(tokens)
    case "quit":
        exit(0)
    default:
        continue  // setoption, stop, ponderhit and others are accepted and ignored
    }
}
