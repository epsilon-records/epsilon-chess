#if os(macOS)
import ChessCore
import Foundation
import Observation

struct GMTurn: Identifiable {
    let id = UUID()
    let position: GMPosition
    let question: String
    let provider: String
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
        return "Previous question: \(question)\nPrevious interpretation (unverified): \(answer.prefix(400))"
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
    var source = GMSource.automatic
    var draft = ""
    var keys: [GMSource: String] = [:]
    var consent = Set<GMSource>()
    private(set) var turns = [GMTurn]()
    private var running: Task<Void, Never>?
    var busy: Bool { running != nil }

    func reset() {
        stop()
        turns.removeAll()
        draft = ""
    }

    func stop() {
        guard let running else { return }
        running.cancel()
        turns[turns.count - 1].status = "Stopped"
        self.running = nil
    }

    func ask(_ model: GameModel, retry: Bool = false, engineOnly: Bool = false, using testProvider: GMProvider? = nil) {
        guard model.permitsGM, model.gm === self, !busy else { return }
        let question = retry ? turns.last?.question ?? "" : draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= 600 else { return }
        let provider: GMProvider?
        #if DEBUG
        let localOnly = engineOnly || captureEngineOnly
        #else
        let localOnly = engineOnly
        #endif
        if localOnly {
            provider = nil
        } else if let testProvider {
            provider = testProvider
        } else if source == .automatic {
            provider = GMDevice.available ? GMDevice() : nil
        } else {
            guard consent.contains(source), let key = keys[source], !key.isEmpty else { return }
            provider = GMCloud(source: source, key: key)
        }
        let position = retry ? turns.last?.position ?? GMPosition(model) : GMPosition(model)
        if !retry { draft = "" }
        let previous = turns.last
        let followUp = !retry && previous?.position.board.fen == position.board.fen &&
            previous?.provider == source.model ? previous?.context : nil
        let index = turns.count
        turns.append(GMTurn(position: position, question: question, provider: provider == nil ? "Epsilon" : source.model))
        running = Task { [weak model, weak self] in
            let facts = await position.evidence()
            guard let self, let model, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.running = nil } }
            guard model.permitsGM else { return }
            self.turns[index].facts = facts
            guard let provider else {
                self.turns[index].status = "Local engine only. I can’t verify a broader plan."
                return
            }
            var buffer = ""
            @MainActor func publish(_ line: String) {
                guard !Task.isCancelled, model.permitsGM, !line.isEmpty else { return }
                self.turns[index].blocks.append(facts.check(line))
            }
            do {
                let prompt = (followUp.map { $0 + "\n" } ?? "") + facts.prompt(question)
                try await provider.stream(prompt) { chunk in
                    buffer += chunk
                    while let newline = buffer.firstIndex(where: { $0.isNewline }) {
                        publish(String(buffer[..<newline]))
                        buffer.removeSubrange(...newline)
                    }
                }
                try Task.checkCancellation()
                publish(buffer)
                if self.turns[index].blocks.isEmpty { throw URLError(.cannotParseResponse) }
            } catch {
                guard !Task.isCancelled else { return }
                self.turns[index].status = "Answer interrupted. See local evidence or retry."
            }
        }
    }
}
#endif
