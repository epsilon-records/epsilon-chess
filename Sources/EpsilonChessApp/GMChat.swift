#if os(macOS)
import ChessCore
import Foundation
import Observation

struct GMTurn: Identifiable {
    let id = UUID()
    let position: GMPosition
    var facts: GMFacts?
    var status: String?

    @MainActor func stale(_ model: GameModel) -> Bool {
        position.board.fen != model.position.fen || position.ply != (model.reviewPly ?? model.record.moves.count)
    }
}

@Observable @MainActor
final class GMChat {
    var expanded = false
    private(set) var turns = [GMTurn]()
    private(set) var running: Task<Void, Never>?
    var busy: Bool { running != nil }

    func reset() {
        stop()
        turns.removeAll()
    }

    func stop() { cancel(status: "Stopped") }

    // Observe the actual transition, even if the player returns before the
    // search finishes or SwiftUI renders the changed board.
    func positionChanged(in model: GameModel) {
        guard busy, turns.last?.stale(model) == true else { return }
        cancel(status: "Review stopped because the position changed.")
    }

    private func cancel(status: String) {
        guard let running else { return }
        running.cancel()
        turns[turns.count - 1].status = status
        self.running = nil
    }

    func review(
        _ model: GameModel,
        gather: @escaping @MainActor (GMPosition) async -> GMFacts = { await $0.evidence() }
    ) {
        guard model.permitsGM, model.gm === self, !busy else { return }
        let position = GMPosition(model)
        let turn = GMTurn(position: position)
        let index = turns.count
        turns.append(turn)
        running = Task { [weak model, weak self] in
            guard !Task.isCancelled else { return }
            let facts = await gather(position)
            guard let self, let model else { return }
            defer {
                if self.turns.last?.id == turn.id { self.running = nil }
            }
            guard !Task.isCancelled, self.turns.last?.id == turn.id, model.permitsGM,
                !turn.stale(model), facts.snapshot.board.fen == position.board.fen,
                facts.snapshot.ply == position.ply
            else { return }
            self.turns[index].facts = facts
        }
    }
}
#endif
