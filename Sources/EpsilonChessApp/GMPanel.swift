#if os(macOS)
import ChessCore
import SwiftUI

struct GMPanel: View {
    let model: GameModel
    @State private var confirm = false
    @State private var keyStatus = ""
    private let suggestions = ["What is the plan here?", "Why was that move a mistake?", "What is Black threatening?"]

    var body: some View {
        @Bindable var chat = model.gm
        if model.permitsGM {
            DisclosureGroup(isExpanded: $chat.expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Coaching help · Casual play and review").font(.caption).foregroundStyle(.secondary)
                    Picker("Provider", selection: $chat.source) {
                        ForEach(GMSource.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .disabled(chat.busy)
                    .onChange(of: chat.source) { keyStatus = "" }
                    if chat.source != .automatic {
                        credentials
                    } else {
                        Text(GMDevice.available ? "Apple Intelligence · Free on device" : "Epsilon engine · Offline")
                            .font(.caption)
                    }
                    Menu("Suggested questions") {
                        ForEach(suggestions, id: \.self) { question in
                            Button(question) { chat.draft = question }
                        }
                    }
                    TextField("Ask about this position", text: $chat.draft, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Ask about this position")
                    if chat.draft.count > 600 { Text("Use 600 characters or fewer.") }
                    HStack {
                        if chat.busy {
                            ProgressView().controlSize(.small).accessibilityLabel("Preparing answer")
                            Button("Stop") { chat.stop() }
                        } else {
                            Button("Ask") { submit() }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.return, modifiers: .command)
                                .disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                          chat.draft.count > 600 || missingKey)
                            if !chat.turns.isEmpty {
                                Button("Retry") { submit(retry: true) }
                                    .help("Repeat the last question at its original position")
                                    .disabled(missingKey)
                            }
                        }
                    }
                    ForEach(chat.turns.reversed()) { turn in
                        Divider()
                        Text(verbatim: turn.question).bold()
                        Text(turn.position.label + (turn.stale(model) ? " · Board changed" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                            .help(turn.position.board.fen)
                        if let facts = turn.facts {
                            if !turn.blocks.isEmpty {
                                Text("\(turn.provider) · Interpretation, may be wrong").font(.caption.bold())
                                ForEach(turn.blocks.indices, id: \.self) { block(turn.blocks[$0]) }
                            }
                            if let status = turn.status { Text(status).foregroundStyle(.secondary) }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Epsilon · \(turn.position.board.sideToMove.name) · \(facts.score ?? "No score")").font(.caption.bold())
                                if !facts.line.isEmpty { block(facts.check("LINE " + facts.line.joined(separator: " "))) }
                                Text(verbatim: facts.explanation).fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        } else if let status = turn.status { Text(status) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            } label: {
                Label("Ask the GM", systemImage: "bubble.left.and.bubble.right").font(.headline)
            }
            .confirmationDialog("Send to \(chat.source.rawValue)?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Send and allow for this session") {
                    chat.consent.insert(chat.source)
                    chat.ask(model, retry: retrying)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your question, the previous exchange for this position with this provider, FEN, turn, recent and legal moves, engine line, score and Procedure explanation go to \(chat.source.rawValue) using your key. They may charge you. No player names, notes or PGN headers are added.")
            }
        }
    }

    private var missingKey: Bool {
        model.gm.source != .automatic && (model.gm.keys[model.gm.source] ?? "").isEmpty
    }

    @State private var retrying = false
    private func submit(retry: Bool = false) {
        let chat = model.gm
        if chat.source != .automatic && !chat.consent.contains(chat.source) {
            retrying = retry
            confirm = true
        } else {
            chat.ask(model, retry: retry)
        }
    }

    @ViewBuilder private var credentials: some View {
        let chat = model.gm
        let source = chat.source
        Text("\(source.model) · Charges may apply").font(.caption)
        SecureField("Your \(source.rawValue) API key", text: Binding(
            get: { chat.keys[source] ?? "" }, set: { chat.keys[source] = $0; keyStatus = "" }
        )).id(source)
        Menu("Keychain") {
            Button("Use saved key") {
                chat.keys[source] = source.savedKey()
                keyStatus = missingKey ? "No key retrieved." : "Loaded from Keychain."
            }
            Button("Save this key") {
                keyStatus = source.saveKey(chat.keys[source]) ? "Saved to Keychain." : "Could not save."
            }.disabled(missingKey)
            Button("Forget key") {
                chat.keys[source] = nil
                chat.consent.remove(source)
                keyStatus = source.saveKey(nil) ? "Key removed." : "Could not delete from Keychain."
            }
        }
        if !keyStatus.isEmpty { Text(keyStatus).font(.caption) }
    }

    @ViewBuilder private func block(_ block: GMBlock) -> some View {
        switch block {
        case .idea(let text): Text(verbatim: text)
        case .withheld: Text("I couldn’t verify that claim.").foregroundStyle(.secondary)
        case .references(let refs):
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 60))], alignment: .leading) {
                ForEach(refs) { GMPreview(reference: $0) }
            }
        }
    }
}

/// Each preview uses the board just before its own move, even in an old answer.
private struct GMPreview: View {
    let reference: GMReference
    @State private var shown = false

    var body: some View {
        Button(reference.label) { shown = true }
            .accessibilityLabel("Show \(reference.label) on board")
            .popover(isPresented: $shown) {
                VStack {
                    Text(reference.label).font(.headline)
                    Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                        ForEach((0..<8).reversed(), id: \.self) { rank in
                            GridRow {
                                Text("\(rank + 1)")
                                ForEach(0..<8, id: \.self) { file in
                                    cell(rank * 8 + file)
                                }
                            }
                        }
                        GridRow {
                            Color.clear.frame(width: 14, height: 14)
                            ForEach(0..<8, id: \.self) { Text(Sq.fileLetter($0)) }
                        }
                    }
                    Button("Close") { shown = false }
                }.padding()
            }
    }

    private func cell(_ square: Int) -> some View {
        let piece = reference.board.board[square]
        let marked = reference.squares.contains(square)
        let dark = (Sq.rank(square) + Sq.file(square)).isMultiple(of: 2)
        return Text(piece?.glyph ?? "").font(.system(size: 24))
            .foregroundStyle(piece?.color == .white ? Color.white : Color.black)
            .shadow(color: .black, radius: 1)
            .frame(width: 32, height: 32)
            .background(marked ? Color.orange : Color.gray.opacity(dark ? 0.9 : 0.45))
            .accessibilityLabel("\(Sq.name(square)), \(piece?.label ?? "empty")\(marked ? ", highlighted" : "")")
    }
}
#endif
