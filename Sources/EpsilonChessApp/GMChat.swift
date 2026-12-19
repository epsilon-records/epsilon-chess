#if os(macOS)
import ChessCore
import Foundation
import Observation

struct GMTurn: Identifiable {
    let id = UUID()
    let position: GMPosition
    let question: String
    var provider: String
    var facts: GMFacts?
    var blocks = [GMBlock]()
    var status: String?

    var context: String {
        let answer = blocks.compactMap { block -> String? in
            switch block {
            case .idea(let text): return text
            case .references(let refs): return refs.map(\.label).joined(separator: " ")
            case .withheld: return nil
            }
        }.joined(separator: " ")
        let excerpt = String(decoding: answer.utf8.prefix(1200), as: UTF8.self)
        return "Previous question: \(question)\nPrevious interpretation (unverified): \(excerpt)"
    }

    @MainActor func stale(_ model: GameModel) -> Bool {
        position.board.fen != model.position.fen || position.ply != (model.reviewPly ?? model.record.moves.count)
    }
}

@Observable @MainActor
final class GMChat {
    #if DEBUG
    var captureEngineOnly = false
    #endif
    var expanded = false
    var source = GMSource.apple {
        didSet { if oldValue != source { stop() } }
    }
    var draft = ""
    var ollama: GMOllama? {
        didSet { if source == .ollama && oldValue != ollama { stop() } }
    }
    var providerName: String {
        source == .apple ? "Apple Intelligence" : "Ollama · " + (ollama?.name ?? "Local")
    }
    private(set) var turns = [GMTurn]()
    private(set) var running: Task<Void, Never>?
    var busy: Bool { running != nil }

    func reset() {
        stop()
        turns.removeAll()
        draft = ""
    }

    func stop() { cancel(status: "Stopped") }

    // Observe the actual transition, even if the player returns before the
    // provider emits its next chunk or SwiftUI renders the changed board.
    func positionChanged(in model: GameModel) {
        guard busy, turns.last?.stale(model) == true else { return }
        cancel(status: "Answer interrupted by a position change. Retry for a complete answer.")
    }

    private func cancel(status: String) {
        guard let running else { return }
        running.cancel()
        turns[turns.count - 1].status = status
        self.running = nil
    }

    static func validQuestion(_ text: String) -> Bool {
        text.utf8.count <= 2400 && text.count <= 600 &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func ask(_ model: GameModel, retry: Bool = false, engineOnly: Bool = false,
             using testProvider: GMProvider? = nil,
             gather: @escaping @MainActor (GMPosition) async -> GMFacts = { await $0.evidence() }) {
        guard model.permitsGM, model.gm === self, !busy else { return }
        if retry && turns.last?.stale(model) != false { return }
        let input = retry ? turns.last?.question ?? "" : draft
        guard Self.validQuestion(input) else { return }
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG
        let localOnly = engineOnly || captureEngineOnly || source == .engine
        #else
        let localOnly = engineOnly || source == .engine
        #endif
        let selection = source
        let selectedModel = ollama
        let position = GMPosition(model)
        if !retry { draft = "" }
        let previous = turns.last
        let followUp = !retry && previous?.status == nil && previous?.position.board.fen == position.board.fen &&
            previous?.provider == providerName ? previous?.context : nil
        let turn = GMTurn(position: position, question: question, provider: localOnly ? "Epsilon" : providerName)
        let index = turns.count
        turns.append(turn)
        running = Task { [weak model, weak self] in
            guard !Task.isCancelled else { return }
            let facts = await gather(position)
            guard let self, let model else { return }
            defer {
                if self.turns.last?.id == turn.id { self.running = nil }
            }
            @MainActor func current() -> Bool {
                guard !Task.isCancelled, self.turns.last?.id == turn.id, model.permitsGM,
                      self.source == selection, selection != .ollama || self.ollama == selectedModel,
                      !turn.stale(model) else { return false }
                return true
            }
            guard current(), facts.snapshot.board.fen == position.board.fen else { return }
            self.turns[index].facts = facts
            let provider: GMProvider?
            if localOnly {
                provider = nil
            } else if let testProvider {
                provider = testProvider
            } else if selection == .apple {
                provider = GMDevice.available ? GMDevice() : nil
            } else {
                provider = selectedModel
            }
            guard let provider else {
                self.turns[index].provider = "Epsilon"
                self.turns[index].status = "Local engine only. I can’t verify a broader plan."
                return
            }
            var buffer = ""
            @MainActor func publish(_ line: String) {
                guard current(), !line.isEmpty, self.turns[index].blocks.count < 4 else { return }
                self.turns[index].blocks.append(facts.check(line))
            }
            do {
                let prompt = (followUp.map { $0 + "\n" } ?? "") + facts.prompt(question)
                guard current() else { return }
                try await provider.stream(prompt) { chunk in
                    guard current() else { return }
                    buffer += chunk
                    while let newline = buffer.firstIndex(where: { $0.isNewline }) {
                        publish(String(buffer[..<newline]))
                        buffer.removeSubrange(...newline)
                    }
                }
                guard current() else { return }
                publish(buffer)
                if self.turns[index].blocks.isEmpty { throw URLError(.cannotParseResponse) }
            } catch {
                guard current() else { return }
                self.turns[index].status = "Answer interrupted. See local evidence or retry."
            }
        }
    }
}
#endif
