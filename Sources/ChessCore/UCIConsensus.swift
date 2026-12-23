#if os(macOS)
import Darwin
import Foundation

/// UCI mate distances are signed from the perspective of the player to move.
package func uciMateDescription(_ moves: Int32) -> String {
    moves < 0 ? "mated in \(moves.magnitude)" : "mate in \(moves)"
}

public struct UCIConsensusEngine: Sendable {
    public let id: String
    public let executable: URL
    public let timeout: TimeInterval

    public init(id: String, executable: URL, timeout: TimeInterval) {
        self.id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.executable = executable.resolvingSymlinksInPath()
        self.timeout = timeout
    }
}

/// Two independent rounds over the same position, executables and limits.
public struct ConsensusComparison: Sendable {
    public let first: EngineConsensus
    public let second: EngineConsensus
    public var repeated: [String: Bool] {
        let earlier = Dictionary(uniqueKeysWithValues: first.opinions.map { ($0.engineID, $0.move.uci) })
        var matches = [String: Bool]()
        for vote in second.opinions {
            if let move = earlier[vote.engineID] { matches[vote.engineID] = move == vote.move.uci }
        }
        return matches
    }

    public static func run(
        position: Position, engines: [UCIConsensusEngine],
        limits: SearchLimits
    ) async throws -> Self {
        try Task.checkCancellation()
        let first = await EngineConsensus.analyze(position: position, engines: engines, limits: limits)
        try Task.checkCancellation()
        let second = await EngineConsensus.analyze(position: position, engines: engines, limits: limits)
        try Task.checkCancellation()
        return Self(first: first, second: second)
    }
}

extension EngineConsensus {
    /// Each worker owns a fresh process. Failed engines never receive a substitute vote.
    public static func analyze(
        position: Position, engines: [UCIConsensusEngine],
        limits: SearchLimits, parallelism: Int = 2
    ) async -> Self {
        let ids = Dictionary(grouping: engines, by: \.id)
        let paths = Dictionary(grouping: engines, by: { $0.executable.path })
        let eligible = engines.filter {
            !$0.id.isEmpty && ids[$0.id]?.count == 1 && paths[$0.executable.path]?.count == 1
                && $0.executable.isFileURL && $0.timeout.isFinite && $0.timeout > 0
        }
        var pending = eligible.makeIterator()
        var results: [String: EngineOpinion] = [:]
        await withTaskGroup(of: EngineOpinion?.self) { group in
            func submit(_ engine: UCIConsensusEngine) {
                group.addTask {
                    // Keep blocking pipe and process waits off Swift's cooperative executor.
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .utility).async {
                            continuation.resume(returning: engine.search(position, limits))
                        }
                    }
                }
            }
            for _ in 0..<min(4, max(1, parallelism)) {
                if let engine = pending.next() { submit(engine) }
            }
            for await opinion in group {
                if let opinion { results[opinion.engineID] = opinion }
                if !Task.isCancelled, let engine = pending.next() { submit(engine) }
            }
        }
        return Self(position: position, opinions: eligible.compactMap { results[$0.id] })
    }
}

private extension UCIConsensusEngine {
    func search(_ position: Position, _ limits: SearchLimits) -> EngineOpinion? {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let child = Process()
        let input = Pipe()
        let output = Pipe()
        let buffer = UCIOutputBuffer(byteLimit: 1 << 20)
        child.executableURL = executable
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting
        let fd = writer.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) != -1,
            fcntl(fd, F_SETFL, O_NONBLOCK) != -1
        else { return nil }

        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { buffer.finish() } else { buffer.append(data) }
        }
        defer { output.fileHandleForReading.readabilityHandler = nil }
        do {
            try child.run()
            defer {
                try? writer.close()
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                child.waitUntilExit()
            }

            func send(_ command: String) throws {
                let data = Data((command + "\n").utf8)
                let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                if written != data.count { throw CocoaError(.fileWriteUnknown) }
            }
            func next() -> String? {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0, let line = buffer.nextLine(timeout: remaining),
                    ProcessInfo.processInfo.systemUptime < deadline
                else { return nil }
                return line
            }
            func expect(_ token: String) -> Bool {
                while let line = next() {
                    if line == token { return true }
                }
                return false
            }

            try send("uci")
            var supportsWDL = false
            while true {
                guard let line = next() else { return nil }
                if line == "uciok" { break }
                let fields = line.split(whereSeparator: \.isWhitespace)
                if fields.starts(with: ["option", "name", "UCI_ShowWDL", "type", "check"]) {
                    supportsWDL = true
                }
            }
            if supportsWDL { try send("setoption name UCI_ShowWDL value true") }
            try send("isready")
            guard expect("readyok") else { return nil }
            try send("position \(position.command)")
            if let seconds = limits.timeLimit, seconds.isFinite, seconds > 0 {
                try send("go movetime \(max(1, Int(min(seconds * 1000, Double(Int32.max)))))")
            } else {
                try send("go depth \(max(1, limits.maxDepth))")
            }

            var wdl: ConsensusWDL?
            var score: String?
            var root: String?
            while let line = next() {
                let words = line.split(whereSeparator: \.isWhitespace)
                if words.first == "bestmove" {
                    guard words.count == 2 || (words.count == 4 && words[2] == "ponder"),
                        let move = position.legalMoves().first(where: { $0.uci == words[1] })
                    else { return nil }
                    return EngineOpinion(
                        engineID: id, move: move, evaluation: root == move.uci ? score : nil,
                        wdl: root == move.uci ? wdl : nil)
                }
                guard words.first == "info", !words.contains("string"),
                    let pv = words.firstIndex(of: "pv"), pv + 1 < words.count
                else { continue }
                if let rank = words.firstIndex(of: "multipv"),
                    rank + 1 >= pv || words[rank + 1] != "1"
                {
                    continue
                }
                root = String(words[pv + 1])
                score = nil
                wdl = nil
                guard let index = words.firstIndex(of: "score"), index + 2 < pv,
                    !words.contains("lowerbound"), !words.contains("upperbound"),
                    let value = Int32(words[index + 2])
                else { continue }
                switch words[index + 1] {
                case "cp": score = String(Double(value) / 100)
                case "mate": score = uciMateDescription(value)
                default: continue
                }
                if let i = words.firstIndex(of: "wdl"), i + 3 < pv,
                    let w = Int(words[i + 1]), let d = Int(words[i + 2]), let l = Int(words[i + 3])
                {
                    wdl = ConsensusWDL(w, d, l)
                }
            }
        } catch { return nil }
        return nil
    }
}
#endif
