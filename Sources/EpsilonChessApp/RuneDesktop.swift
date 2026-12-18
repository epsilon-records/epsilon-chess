#if os(macOS)
import AppKit
import ChessCore

/// Rune owns presentation. All chess state, including in-flight searches and
/// persistence, stays on the same actor as the SwiftUI client.
@MainActor
final class RuneSession {
    let game: GameModel
    private var notice = ""
    private let panels = RunePanels()

    func importText(_ text: String, fen: Bool) {
        guard game.canImportGame else { return }
        if fen {
            notice = game.loadPosition(fen: text.trimmingCharacters(in: .whitespacesAndNewlines)) ? "" : "Invalid FEN"
        } else {
            do {
                let imported = try PGNImporter.importGame(text)
                game.loadImportedGame(imported)
                notice = ""
            } catch { notice = "Invalid PGN" }
        }
    }

    private func fileDialog(_ action: String) {
        let fen = action.hasSuffix("FEN")
        do {
            if action.hasPrefix("Open") {
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = false
                guard panel.runModal() == .OK, let url = panel.url else { return }
                let input = try String(contentsOf: url, encoding: .utf8)
                importText(input, fen: fen)
            } else {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = fen ? "position.fen" : "game.pgn"
                let output = fen ? game.position.fen : game.annotatedPGN
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try output.write(to: url, atomically: true, encoding: .utf8)
                notice = "Saved " + url.lastPathComponent
            }
        } catch { notice = error.localizedDescription }
    }

    private var automatic = Commentary.automatic

    // Rune polls the shared settings even when its native Settings sheet is open.
    private func syncVoice() {
        let preference = Commentary.automatic
        if preference != automatic {
            automatic = preference
            if preference { game.commentary.resetGame() }
            else { game.commentary.stop() }
        }
        if game.permitsCommentary && game.result == nil { game.commentary.startIfAutomatic() }
    }

    private var qualityEnabled = AppSettings.shared.liveQuality

    init(_ game: GameModel) {
        self.game = game
        game.requestDisplayedQuality()
    }

    func dispatch(_ action: String) {
        if action.isEmpty { return }
        syncVoice()
        notice = ""
        let boardInputAllowed = game.promotionChoices == nil && game.pendingMove == nil
        if let square = Sq.parse(action) {
            if boardInputAllowed { game.tap(square) }
            return
        }
        let ply = game.reviewPly ?? game.record.moves.count
        if action.hasPrefix("drop ") || action.hasPrefix("arrow ") {
            let arrow = action.hasPrefix("arrow ")
            let path = action.dropFirst(arrow ? 6 : 5)
            guard boardInputAllowed, path.count == 4,
                  let from = Sq.parse(String(path.prefix(2))),
                  let to = Sq.parse(String(path.suffix(2))) else { return }
            if arrow { game.addAnnotationArrow(from: from, to: to) }
            else if game.beginDrag(from) { game.drop(from: from, to: to) }
            return
        }
        if action.hasPrefix("mark "), let square = Sq.parse(String(action.dropFirst(5))) {
            if boardInputAllowed { game.toggleAnnotationSquare(square) }
            return
        }
        switch action {
        case "Cancel":
            game.cancelPendingMove()
            game.cancelPremove()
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
        case "Silence": game.commentary.stop()
        case "Speak" where game.permitsCommentary: game.commentary.start()
        case "Captions" where game.permitsCommentary: game.commentary.start(speak: false)
        case "Hint": game.requestHint()
        case "Analyze": game.startAnalysis()
        case "Halt": game.stopAnalysis()
        case "Paste PGN", "Paste FEN":
            let input = NSPasteboard.general.string(forType: .string) ?? ""
            importText(input, fen: action == "Paste FEN")
        case "Open PGN", "Open FEN", "Save PGN", "Save FEN":
            DispatchQueue.main.async { self.fileDialog(action) }
        case "Board", "Setup", "Event", "Gallery", "Library", "Settings", "Coach", "Explorer", "Repertoire":
            if action == "Coach" {
                guard game.canOpenAnalysis else { notice = "Wait for a completed move to review."; return }
                if game.moveAnalysis.isEmpty && !game.isAnalyzing { game.startAnalysis() }
            }
            if action == "Explorer" { game.beginOpeningExplorer() }
            DispatchQueue.main.async { self.panels.show(action, game: self.game) }
        case "PGN link", "FEN link":
            let replay = action == "PGN link"
            guard let url = ContentView.shareLink(content: replay ? game.annotatedPGN : game.position.fen,
                                                   key: replay ? "pgn" : "fen") else {
                notice = "Cannot create link"
                return
            }
            NSPasteboard.general.clearContents()
            notice = NSPasteboard.general.setString(url, forType: .string) ? "Link copied" : "Copy failed"
        case "Copy PGN", "Copy FEN":
            let output = action == "Copy PGN" ? game.annotatedPGN : game.position.fen
            NSPasteboard.general.clearContents()
            notice = NSPasteboard.general.setString(output, forType: .string) ? "Copied" : "Copy failed"
        default:
            if let choice = game.promotionChoices,
               let kind = GameModel.Promotion.kinds.first(where: { $0.name == action }) {
                game.choosePromotion(kind, for: choice)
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
        let settings = AppSettings.shared
        let choice = settings.showExplanations ? game.lastChoice : nil
        let hint = game.isReviewing ? nil : game.hint
        let decision = hint ?? choice?.decision
        var coach = [review?.classification, review?.evaluation, review?.bestMove].compactMap { $0 }
        if let decision {
            let heading = hint == nil ? "Engine reasoning" : "Hint"
            coach.append("\(heading) · \(decision.san)")
            coach.append(decision.summary)
            if let choice, hint == nil {
                coach.append(choice.explanation)
                if let before = choice.before { coach.append("Before \(decision.san) · " + before) }
                if let after = choice.after { coach.append("After \(decision.san) · " + after) }
                if let verification = decision.notes.first(where: { $0.step == .verification }) {
                    coach.append(verification.text)
                }
            }
            if !decision.line.isEmpty { coach.append("Line · " + decision.line) }
            if let score = decision.evaluation { coach.append("Mover’s score · " + score) }
        }
        // The player may already have moved again since the recorded decision.
        // Keep the displayed board independent of that earlier pair of positions.
        let positionContext = settings.showExplanations ? game.displayedPositionExplanation : nil
        let captures = [PieceColor.white, .black].map { side in
            game.record.captured(by: side, through: ply).map { $0.color.name + " " + $0.kind.name }
        }
        let legend = MoveLegend.entries.map { [MoveQuality.symbol(for: $0.label), $0.label, $0.meaning] }
        let draggable = game.draggableColor
        let origins = game.position.board.enumerated().compactMap { (index, piece) -> Int? in
            guard let piece, piece.color == draggable else { return nil }
            return index
        }
        let pieces = game.position.board.map { piece -> String in
            guard let piece else { return "" }
            return piece.color.name + " " + piece.kind.name
        }
        syncVoice()
        let audio = GameAudio.shared
        if audio.musicActive != (game.result == nil) { audio.musicActive = game.result == nil }
        let visible = !game.isReviewing
        if audio.gameVisible != visible { audio.gameVisible = visible }
        if qualityEnabled != AppSettings.shared.liveQuality {
            qualityEnabled = AppSettings.shared.liveQuality
            game.qualityPreferenceChanged()
        }
        let quality = game.displayedQuality
        let state: [String: Any] = [
            "caption": game.permitsCommentary ? game.commentary.caption : "",
            "voice_allowed": game.permitsCommentary,
            "voice_mode": game.permitsCommentary ? game.commentary.modeLabel : "",
            "position_context": positionContext ?? "",
            "commentary": game.permitsCommentary && game.commentary.enabled,
            "captures": captures, "legend": legend,
            "badge": quality?.symbol ?? "", "explanation": quality?.explanation ?? "",
            "arrows": game.annotationArrows.map { [$0.from, $0.to] }, "origins": origins,
            "marks": game.annotationSquares.sorted(), "pieces": pieces, "white": game.whiteAtBottom,
            "selected": game.selected ?? -1, "targets": game.legalTargets.sorted(),
            "last": game.lastMove.map { [$0.from, $0.to] } ?? [],
            "queued": game.premove.map { [$0.from, $0.to] } ?? [],
            "promotions": game.promotionChoices == nil ? [] : GameModel.Promotion.kinds.map { $0.name },
            "pending": game.pendingMove?.uci ?? "",
            "status": game.status, "notice": game.storageError ?? game.analysisError ?? notice,
            "clocks": [clock(.white), clock(.black)],
            "control": game.preferredTimeControl?.label ?? "Untimed",
            "moves": game.record.sanMoves.prefix(ply).suffix(10).joined(separator: "  "),
            "match_running": game.isEngineMatchRunning, "analyzing": game.isAnalyzing,
            "analysis": game.isAnalyzing ? "Analyzing \(game.analysisProgress)/\(game.analysisTotal)" : coach.joined(separator: "\n")
        ]
        return try JSONSerialization.data(withJSONObject: state)
    }
}

@MainActor
struct RuneDesktop {
    typealias Callback = @convention(c) (UnsafePointer<CChar>) -> UnsafePointer<CChar>?
    typealias Run = @convention(c) (Callback) -> Void
    static let session = RuneSession(GameModel(competitive: false))
    // Borrowed by Rune only until the next synchronous call on the UI thread.
    static var response: NSString = ""

    static func libraryURL(bundle: URL, source: String = #filePath) -> URL {
        if bundle.pathExtension == "app" {
            return bundle.appendingPathComponent("Contents/Frameworks/libepsilon_desktop.dylib")
        }
        // SwiftPM executables have no app bundle. Use the build checkout,
        // never the current directory or an environment-controlled path.
        return URL(fileURLWithPath: source).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("desktop/target/release/libepsilon_desktop.dylib")
    }

    static func run() {
        let path = libraryURL(bundle: Bundle.main.bundleURL)
        guard let library = dlopen(path.path, RTLD_NOW | RTLD_LOCAL),
              let symbol = dlsym(library, "epsilon_run") else {
            let reason = dlerror().map { String(cString: $0) } ?? "Missing Rune entry point"
            fputs("Cannot load Rune. Run scripts/build-rune.sh for a development build, or launch with --swiftui.\n\(reason)\n", stderr)
            exit(EXIT_FAILURE)
        }
        let run = unsafeBitCast(symbol, to: Run.self)
        let callback: Callback = { action in
            MainActor.assumeIsolated {
                RuneDesktop.session.dispatch(String(cString: action))
                guard let data = try? RuneDesktop.session.snapshot() else { return nil }
                RuneDesktop.response = NSString(data: data, encoding: String.Encoding.utf8.rawValue)!
                return RuneDesktop.response.utf8String
            }
        }
        run(callback)
    }
}
#endif
