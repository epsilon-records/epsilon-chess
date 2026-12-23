#if os(macOS)
import ChessCore
import SwiftUI

struct BoardEditor: View {
    let model: GameModel
    let session: GameModel.EditorSession
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PositionDraft
    @State private var validation: Result<Position, PositionDraft.Invalid>
    @State private var brush: Piece? = Piece(.pawn, .white)
    @State private var confirming = false
    @State private var analysis: String?
    @State private var analyzing = false
    @FocusState private var focused: Int?
    private let settings = AppSettings.shared

    init(model: GameModel, session: GameModel.EditorSession) {
        self.model = model
        self.session = session
        let initial = PositionDraft(session.position)
        _draft = State(initialValue: initial)
        _validation = State(initialValue: initial.validate())
    }

    var body: some View {
        let current = model.canContinueEditing(session)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Board Editor").font(.title2.bold())
                Spacer()
                Button("Revert") { draft = PositionDraft(session.position) }
                Button("Starting Position") { draft = PositionDraft(.start) }
                Button("Clear Board") { draft.clear() }
            }
            HStack(alignment: .top, spacing: 20) {
                board
                controls.frame(width: 290)
            }
            .disabled(analyzing || !current)
            Text(draft.fen).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            Divider()
            if !current {
                Text("The game changed. Close the editor and reopen it to continue.")
            } else {
                switch validation {
                case .failure(let reason):
                    Label(reason.message, systemImage: "exclamationmark.triangle")
                case .success(let position):
                    if position.hasLegalMove {
                        Label(
                            position.isInCheck ? "Valid position · King in check" : "Valid position",
                            systemImage: "checkmark.circle")
                    } else {
                        Text(GameRecord(start: position).result?.description ?? "Game over")
                    }
                }
            }
            if current, let analysis {
                ScrollView { Text(analysis).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(height: 64)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                let position = try? validation.get()
                Group {
                    Button(analyzing ? "Analyzing…" : "Analyze") { analyzing = true }
                    Button("Play…") { confirming = true }.buttonStyle(.borderedProminent)
                }
                .disabled(!current || position?.hasLegalMove != true || analyzing)
            }
        }
        .padding(20)
        .frame(width: 766)
        .onChange(of: draft) {
            validation = draft.validate()
            analysis = nil
            analyzing = false
        }
        .task(id: analyzing) {
            guard analyzing, current, case let .success(position) = validation, position.hasLegalMove else { return }
            let decision = await Task.detached(priority: .userInitiated) {
                ProcedureEngine(limits: SearchLimits(maxDepth: 5, timeLimit: 1)).decide(position)
            }.value
            guard !Task.isCancelled else { return }
            analyzing = false
            if let decision {
                let details: [String?] = [decision.san, decision.evaluation, decision.line, decision.summary]
                analysis = details.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            } else {
                analysis = "Epsilon could not analyze this position."
            }
        }
        .confirmationDialog("Replace the current game?", isPresented: $confirming) {
            Button("Replace and Play", role: .destructive) {
                if model.playDraft(draft, session: session, confirmed: true) { dismiss() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unsaved progress will be lost. You will play as \(draft.turn.name).")
        }
    }

    private var board: some View {
        VStack(spacing: 0) {
            ForEach(0..<8, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { file in
                        square((7 - row) * 8 + file)
                    }
                }
            }
        }
        .onMoveCommand { direction in
            guard let square = focused else { return }
            let file = Sq.file(square), rank = Sq.rank(square)
            switch direction {
            case .left: focused = Sq.make(file - 1, rank) ?? square
            case .right: focused = Sq.make(file + 1, rank) ?? square
            case .up: focused = Sq.make(file, rank + 1) ?? square
            case .down: focused = Sq.make(file, rank - 1) ?? square
            default: break
            }
        }
    }

    private func square(_ index: Int) -> some View {
        let light = (Sq.rank(index) + Sq.file(index)) % 2 == 1
        let theme = settings.boardTheme
        let piece = draft.board[index]
        return Button {
            draft.place(brush, at: index)
        } label: {
            ZStack(alignment: .topLeading) {
                Rectangle().fill(light ? theme.light : theme.dark)
                if let piece {
                    PieceView(piece: piece, style: settings.pieceStyle, size: 50)
                        .frame(width: 52, height: 52)
                }
                if Sq.file(index) == 0 || Sq.rank(index) == 0 {
                    Text(Sq.name(index)).font(.system(size: 9, weight: .bold))
                        .foregroundStyle(light ? theme.dark : theme.light).padding(1)
                }
            }.frame(width: 52, height: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($focused, equals: index)
        .overlay { if focused == index { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3) } }
        .onKeyPress(.delete) {
            draft.place(nil, at: index); return .handled
        }
        .onKeyPress(.return) {
            draft.place(brush, at: index); return .handled
        }
        .accessibilityLabel(Sq.name(index))
        .accessibilityValue(piece.map { "\($0.color.name) \($0.kind.name)" } ?? "Empty")
        .accessibilityHint(brush.map { "Place \($0.color.name) \($0.kind.name)" } ?? "Remove piece")
        .accessibilityAction(named: "Remove piece") { draft.place(nil, at: index) }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a piece, then select squares. Use arrow keys to navigate and Return to place.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Tool", selection: $brush) {
                Text("Remove piece").tag(nil as Piece?)
                ForEach(PieceColor.allCases, id: \.self) { color in
                    ForEach(PieceKind.allCases, id: \.self) { kind in
                        Text("\(color.name) \(kind.name)").tag(Optional(Piece(kind, color)))
                    }
                }
            }
            Picker("Turn", selection: $draft.turn) {
                Text("White").tag(PieceColor.white)
                Text("Black").tag(PieceColor.black)
            }.pickerStyle(.segmented)
            Divider()
            Text("Castling rights").font(.headline)
            HStack {
                VStack(alignment: .leading) {
                    right("White kingside", "K")
                    right("White queenside", "Q")
                }
                VStack(alignment: .leading) {
                    right("Black kingside", "k")
                    right("Black queenside", "q")
                }
            }
            Picker("En passant", selection: $draft.target) {
                Text("None").tag("-")
                ForEach(Array(16...23) + Array(40...47), id: \.self) { index in
                    Text(Sq.name(index)).tag(Sq.name(index))
                }
            }
            Stepper("Halfmove clock  \(draft.halfmove)", value: $draft.halfmove, in: PositionDraft.halfmoveRange)
            Stepper("Move number  \(draft.fullmove)", value: $draft.fullmove, in: PositionDraft.fullmoveRange)
            Text("Analyze keeps your current game. Its clock continues while editing.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func right(_ label: String, _ flag: Character) -> some View {
        Toggle(
            label,
            isOn: Binding(
                get: { draft.rights.contains(flag) },
                set: { enabled in
                    if enabled { draft.rights.insert(flag) } else { draft.rights.remove(flag) }
                }))
    }
}
#endif
