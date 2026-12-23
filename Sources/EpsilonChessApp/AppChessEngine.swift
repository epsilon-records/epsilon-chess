import ChessCore
import Foundation
#if os(macOS)
import Darwin
#endif

/// Cancellation handle for an in-flight engine search. External UCI processes are
/// terminated immediately; the built-in search is discarded at its bounded completion.
final class EngineCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    #if os(macOS)
    private var process: Process?
    private var wakeReader: (@Sendable () -> Void)?
    #endif

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    #if os(macOS)
    #if DEBUG
    var runningProcess: Process? {
        lock.lock()
        defer { lock.unlock() }
        return process
    }
    #endif

    func attach(_ process: Process, wakeReader: @escaping @Sendable () -> Void = {}) {
        lock.lock()
        self.process = process
        self.wakeReader = wakeReader
        let shouldTerminate = cancelled
        lock.unlock()
        if shouldTerminate {
            wakeReader()
            if process.isRunning { process.terminate() }
        }
    }

    func detach(_ process: Process) {
        lock.lock()
        if self.process === process {
            self.process = nil
            wakeReader = nil
        }
        lock.unlock()
    }
    #endif

    func cancel() {
        lock.lock()
        cancelled = true
        #if os(macOS)
        let activeProcess = process
        let wake = wakeReader
        #endif
        lock.unlock()
        #if os(macOS)
        wake?()
        if let activeProcess, activeProcess.isRunning { activeProcess.terminate() }
        #endif
    }
}

/// Selects the app's built-in procedure engine or a user-installed UCI engine.
/// The built-in engine is always available and remains the default.
struct AppChessEngine: Sendable {
    let limits: SearchLimits
    let choice: EngineChoice
    let executablePath: String
    let multiPV: Int
    var fallbackOnExternalFailure: Bool = true
    var reconsiderBookMove: Move? = nil

    func decide(_ position: Position, cancellation: EngineCancellationToken? = nil) -> Decision? {
        guard cancellation?.isCancelled != true else { return nil }
        if choice != .epsilon {
            #if os(macOS)
            if !executablePath.isEmpty,
                let decision = UCIProcessEngine(
                    path: executablePath, limits: limits, multiPV: multiPV, cancellation: cancellation,
                    neural: choice == .neural
                ).decide(position)
            {
                return decision
            }
            guard fallbackOnExternalFailure, cancellation?.isCancelled != true else { return nil }
            let reason =
                choice == .neural
                ? "Neural v1 unavailable. Using classical Epsilon"
                : executablePath.isEmpty ? "No external UCI executable configured" : "External UCI engine unavailable"
            if let fallback = ProcedureEngine(limits: limits).decide(position), cancellation?.isCancelled != true {
                return Decision(
                    move: fallback.move, san: fallback.san, source: fallback.source,
                    summary: "\(reason); Epsilon Engine fallback. \(fallback.summary)",
                    notes: fallback.notes, line: fallback.line, evaluation: fallback.evaluation)
            }
            return nil
            #else
            let decision = ProcedureEngine(limits: limits).decide(position)
            return cancellation?.isCancelled == true ? nil : decision
            #endif
        }
        guard let decision = ProcedureEngine(limits: limits).decide(position),
            cancellation?.isCancelled != true
        else { return nil }
        return checked(decision, in: position, cancellation: cancellation)
    }

    func checked(_ decision: Decision, in position: Position, cancellation: EngineCancellationToken? = nil) -> Decision?
    {
        guard choice == .epsilon, limits.useBook, decision.source == .book,
            decision.move == reconsiderBookMove
        else { return decision }
        var search = limits
        search.useBook = false
        guard let fresh = ProcedureEngine(limits: search).decide(position),
            cancellation?.isCancelled != true,
            position.legalMoves().contains(fresh.move)
        else { return nil }
        return Decision(
            move: fresh.move, san: fresh.san, source: fresh.source,
            summary:
                "Self-play: more losses and draws combined than wins with \(decision.san). Searched instead. \(fresh.summary)",
            notes: fresh.notes, line: fresh.line, evaluation: fresh.evaluation, variations: fresh.variations)
    }

}

#if os(macOS)
private struct UCIProcessEngine {
    let path: String
    let limits: SearchLimits
    let multiPV: Int
    let cancellation: EngineCancellationToken?
    let neural: Bool

    func decide(_ position: Position) -> Decision? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        do { try Stockfish.checkManaged(URL(fileURLWithPath: path)) } catch { return nil }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let buffer = UCIOutputBuffer()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        process.executableURL = URL(fileURLWithPath: path)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { buffer.finish() } else { buffer.append(data) }
        }

        do {
            try process.run()
            cancellation?.attach(process) { buffer.finish() }
            defer {
                cancellation?.detach(process)
                output.fileHandleForReading.readabilityHandler = nil
                if cancellation?.isCancelled != true, process.isRunning {
                    try? input.fileHandleForWriting.write(contentsOf: Data("quit\n".utf8))
                }
                if process.isRunning { process.terminate() }
                // Never pin a search worker on an engine that ignores quit and SIGTERM.
                if exited.wait(timeout: .now() + .milliseconds(250)) == .timedOut, process.isRunning {
                    let pid = process.processIdentifier
                    if pid > 0 { _ = Darwin.kill(pid, SIGKILL) }
                    _ = exited.wait(timeout: .now() + .seconds(1))
                }
                buffer.finish()
            }

            func send(_ command: String) throws {
                guard cancellation?.isCancelled != true else { throw CancellationError() }
                try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
            }

            try send("uci")
            var engineName = "External UCI engine"
            var multiPVMaximum = 1
            let handshakeDeadline = Date().addingTimeInterval(8)
            var handshakeComplete = false
            while cancellation?.isCancelled != true, Date() < handshakeDeadline,
                let line = buffer.nextLine(timeout: max(0.01, handshakeDeadline.timeIntervalSinceNow))
            {
                if line.hasPrefix("id name ") { engineName = String(line.dropFirst(8)) }
                let optionTokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
                if line.lowercased().hasPrefix("option name multipv "),
                    let maxIndex = optionTokens.firstIndex(of: "max"),
                    maxIndex + 1 < optionTokens.count
                {
                    multiPVMaximum = max(1, Int(optionTokens[maxIndex + 1]) ?? 1)
                }
                if line == "uciok" { handshakeComplete = true; break }
            }
            guard handshakeComplete else { return nil }

            let requestedMultiPV = min(5, max(1, multiPV))
            if multiPVMaximum > 1 && requestedMultiPV > 1 {
                try send("setoption name MultiPV value \(min(requestedMultiPV, multiPVMaximum))")
            }
            if neural { try send("setoption name EpsilonEvaluator value Neural") }
            try send("isready")
            var confirmed = false
            let readyDeadline = Date().addingTimeInterval(8)
            var ready = false
            while cancellation?.isCancelled != true, Date() < readyDeadline,
                let line = buffer.nextLine(timeout: max(0.01, readyDeadline.timeIntervalSinceNow))
            {
                if line == "info string EpsilonEvaluator Neural v1" { confirmed = true }
                if line == "readyok" { ready = true; break }
            }
            guard ready, !neural || confirmed else { return nil }

            try send("position \(position.command)")
            if let seconds = limits.timeLimit, seconds > 0 {
                try send("go movetime \(max(1, Int(seconds * 1000)))")
            } else {
                try send("go depth \(max(1, limits.maxDepth))")
            }

            var rankedLines: [Int: (evaluation: String?, pv: [String])] = [:]
            let searchTimeout = max(30, (limits.timeLimit ?? 0) + 15)
            let searchDeadline = Date().addingTimeInterval(searchTimeout)
            var bestMove: String?
            while cancellation?.isCancelled != true, Date() < searchDeadline,
                let line = buffer.nextLine(timeout: max(0.01, searchDeadline.timeIntervalSinceNow))
            {
                let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
                guard let first = tokens.first else { continue }
                if first == "info", !tokens.contains("string") {
                    let rank =
                        tokens.firstIndex(of: "multipv").flatMap { $0 + 1 < tokens.count ? Int(tokens[$0 + 1]) : nil }
                        ?? 1
                    var lineEvaluation: String?
                    // A bound still carries a usable PV, but gives no exact evaluation.
                    if let score = tokens.firstIndex(of: "score"), score + 2 < tokens.count,
                        !tokens.contains("lowerbound"), !tokens.contains("upperbound")
                    {
                        if tokens[score + 1] == "cp", let cp = Double(tokens[score + 2]) {
                            lineEvaluation = String(format: "%.2f", cp / 100)
                        } else if tokens[score + 1] == "mate", let moves = Int32(tokens[score + 2]) {
                            lineEvaluation = uciMateDescription(moves)
                        }
                    }
                    if let pvIndex = tokens.firstIndex(of: "pv"), pvIndex + 1 < tokens.count {
                        let linePV = Array(tokens[(pvIndex + 1)...])
                        rankedLines[rank] = (lineEvaluation, linePV)
                    }
                } else if first == "bestmove", tokens.count > 1 {
                    bestMove = tokens[1]
                    break
                }
            }
            guard cancellation?.isCancelled != true, let uci = bestMove,
                let move = position.legalMoves().first(where: { $0.uci == uci })
            else {
                return nil
            }

            let variations = rankedLines.keys.sorted().compactMap { rank -> AnalysisVariation? in
                guard let entry = rankedLines[rank] else { return nil }
                var lineGame = GameRecord(start: position)
                for token in entry.pv {
                    guard let next = lineGame.current.legalMoves().first(where: { $0.uci == token }),
                        lineGame.play(next)
                    else { break }
                }
                let sanLine = lineGame.sanMoves.joined(separator: " ")
                guard !sanLine.isEmpty else { return nil }
                return AnalysisVariation(rank: rank, evaluation: entry.evaluation, line: sanLine)
            }
            // A UCI engine may choose a lower-ranked move or report no PV for
            // bestmove. Only use a legally replayed line with the exact root UCI.
            let chosen = variations.first { rankedLines[$0.rank]?.pv.first == uci }
            return Decision(
                move: move, san: position.san(move), source: neural ? .neural : .quiet,
                summary: neural ? "Epsilon Neural v1 experimental search." : "Selected by \(engineName).", notes: [],
                line: chosen?.line ?? "", evaluation: chosen?.evaluation,
                variations: chosen == nil ? [] : variations)
        } catch {
            return nil
        }
    }
}
#endif
