#if os(macOS)
import AppKit
import ChessCore

/// Rune owns presentation. All chess state, including in-flight searches and
/// persistence, stays on the same actor as the SwiftUI client.
@MainActor
final class RuneSession {
    let game: GameModel
    private var notice = ""

    init(_ game: GameModel) { self.game = game }

    func dispatch(_ action: String) {
        if action.isEmpty { return }
        notice = ""
        if let square = Sq.parse(action) {
            if game.promotionChoices == nil && game.pendingMove == nil { game.tap(square) }
            return
        }
        let ply = game.reviewPly ?? game.record.moves.count
        switch action {
        case "Cancel":
            game.cancelPendingMove()
            game.cancelPremove()
            game.promotionChoices = nil
        case "Confirm": game.confirmPendingMove()
        case "Flip": game.flipped.toggle()
        case "Undo" where game.canUndo: game.undo()
        case "Draw" where game.canOfferDraw: game.offerDraw()
        case "Resign" where game.canResign: game.resign()
        case "White": game.newGame(as: .white)
        case "Black": game.newGame(as: .black)
        case "Local": game.newLocalGame()
        case "Clock":
            let options = TimeControl.presets
            if let current = game.preferredTimeControl, let index = options.firstIndex(of: current) {
                game.preferredTimeControl = index + 1 < options.count ? options[index + 1] : nil
            } else { game.preferredTimeControl = options.first }
        case "Match": _ = game.startEngineMatch(game.preferredEngineMatchSettings)
        case "Stop": game.stopEngineMatch()
        case "First": game.reviewMove(0)
        case "Back": game.reviewMove(max(0, ply - 1))
        case "Next": game.reviewMove(min(game.record.moves.count, ply + 1))
        case "Live": game.reviewMove(nil)
        case "Hint": game.requestHint()
        case "Analyze": game.startAnalysis()
        case "Halt": game.stopAnalysis()
        case "Paste PGN", "Paste FEN":
            let input = NSPasteboard.general.string(forType: .string) ?? ""
            if action == "Paste FEN" {
                if !game.loadPosition(fen: input) { notice = "Invalid FEN" }
            } else {
                do { game.loadImportedGame(try PGNImporter.importGame(input)) }
                catch { notice = "Invalid PGN" }
            }
        case "Copy PGN", "Copy FEN":
            let output = action == "Copy PGN" ? game.annotatedPGN : game.position.fen
            NSPasteboard.general.clearContents()
            notice = NSPasteboard.general.setString(output, forType: .string) ? "Copied" : "Copy failed"
        default:
            if let move = game.promotionChoices?.first(where: { $0.promotion?.name == action }) {
                game.promotionChoices = nil
                game.choosePromotion(move)
            }
        }
    }

    func snapshot() throws -> Data {
        func clock(_ color: PieceColor) -> String {
            guard let seconds = game.timeLeft(color) else { return "—" }
            let n = Int(seconds.rounded(.up))
            return String(format: "%d:%02d", n / 60, n % 60)
        }
        let ply = game.reviewPly ?? game.record.moves.count
        let review = game.moveAnalysis.first { $0.ply == ply }
        let decision = game.hint ?? (game.isReviewing ? nil : game.lastDecision)
        let coach = [review?.classification, review?.evaluation, review?.bestMove,
                     decision?.san, decision?.evaluation, decision?.line, decision?.summary]
            .compactMap { $0 }.joined(separator: "  ")
        let pieces = game.position.board.map { piece -> String in
            guard let piece else { return "" }
            return piece.color.name + " " + piece.kind.name
        }
        let state: [String: Any] = [
            "pieces": pieces, "white": game.whiteAtBottom,
            "selected": game.selected ?? -1, "targets": game.legalTargets.sorted(),
            "last": game.lastMove.map { [$0.from, $0.to] } ?? [],
            "queued": game.premove.map { [$0.from, $0.to] } ?? [],
            "promotions": game.promotionChoices?.compactMap { $0.promotion?.name } ?? [],
            "pending": game.pendingMove?.uci ?? "",
            "status": game.status, "notice": game.storageError ?? game.analysisError ?? notice,
            "clocks": [clock(.white), clock(.black)],
            "control": game.preferredTimeControl?.label ?? "Untimed",
            "moves": game.record.sanMoves.prefix(ply).suffix(10).joined(separator: "  "),
            "match_running": game.isEngineMatchRunning, "analyzing": game.isAnalyzing,
            "analysis": game.isAnalyzing ? "Analyzing \(game.analysisProgress)/\(game.analysisTotal)" : coach
        ]
        return try JSONSerialization.data(withJSONObject: state)
    }
}

#if RUNE_DESKTOP
@main
@MainActor
struct RuneDesktop {
    typealias Callback = @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?
    typealias Run = @convention(c) (Callback) -> Void
    static let session = RuneSession(GameModel(competitive: false))
    // Borrowed by Rune only until the next synchronous call on the UI thread.
    static var response: NSString = ""

    static func main() {
        let path = Bundle.main.privateFrameworksURL!.appendingPathComponent("libepsilon_desktop.dylib")
        guard let library = dlopen(path.path, RTLD_NOW | RTLD_LOCAL),
              let symbol = dlsym(library, "epsilon_run") else { fatalError(String(cString: dlerror())) }
        unsafeBitCast(symbol, to: Run.self) { action in
            MainActor.assumeIsolated {
                session.dispatch(String(cString: action))
                guard let data = try? session.snapshot() else { return nil }
                response = NSString(data: data, encoding: String.Encoding.utf8.rawValue)!
                return response.utf8String
            }
        }
    }
}
#endif
#endif
