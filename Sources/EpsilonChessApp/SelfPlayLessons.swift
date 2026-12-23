import ChessCore
import Foundation

/// Separate from the human book. A result is a reason to check a book suggestion,
/// never a score bonus or a reason to force a historical move.
struct SelfPlayLessons: Codable, Sendable {
    struct Game: Codable, Sendable {
        let id: String
        let white: String
        let black: String
        let winner: String?

        var summary: String {
            "White \(white) · Black \(black) · " + (winner.map { "\($0) won" } ?? "Draw")
        }
    }

    static let key = "engineMatchLessons.v1"
    var enabled = true
    private(set) var games: [Game] = []

    init(enabled: Bool = true) { self.enabled = enabled }

    var preview: String {
        guard enabled else { return "Learning and use are off." }
        var game = GameRecord()
        let white = reconsider(in: game)?.uci ?? "none"
        guard let latest = games.first,
            let move = game.current.legalMoves().first(where: { $0.uci == latest.white }),
            game.play(move)
        else { return "White to recheck: \(white)" }
        let black = reconsider(in: game)?.uci ?? "none"
        return "Recheck White: \(white) · Black after \(latest.white): \(black)"
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key),
            let value = try? JSONDecoder().decode(Self.self, from: data)
        else { return Self() }
        return value
    }

    func save(to defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }

    mutating func record(id: String, game: GameRecord) {
        guard enabled, game.start == .start, let result = game.result, game.adjudication == nil,
            game.moves.count >= 2, !games.contains(where: { $0.id == id })
        else { return }
        games.insert(
            Game(
                id: id, white: game.moves[0].uci, black: game.moves[1].uci,
                winner: result.winner?.name), at: 0)
        games = Array(games.prefix(200))
    }

    /// Only the initial position and its immediate replies qualify. Reuse the
    /// opening book's legal-move filtering and deterministic frequency tie-break.
    func reconsider(in game: GameRecord) -> Move? {
        guard enabled, game.start == .start, game.moves.count < 2 else { return nil }
        let position = game.current
        let first = game.moves.first?.uci
        var balance: [String: Int] = [:]
        for sample in games {
            if let first, first != sample.white { continue }
            let move = first == nil ? sample.white : sample.black
            balance[move, default: 0] += sample.winner == position.sideToMove.name ? -1 : 1
        }
        var book = LearnedOpeningBook()
        for move in position.legalMoves() {
            for _ in 0..<max(0, balance[move.uci, default: 0]) {
                book.record(position: position, move: move)
            }
        }
        return book.bestMove(in: position)
    }
}

extension EngineMatchSettings {
    var isSelfPlay: Bool { firstEngine.choice == .epsilon && secondEngine.choice == .epsilon }
}
