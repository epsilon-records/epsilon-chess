#if os(macOS)
import ChessCore
import SwiftUI

struct GMPanel: View {
    let model: GameModel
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
                    if chat.source == .ollama {
                        GMOllamaPicker(chat: chat)
                    } else {
                        Text(chat.source == .apple && GMDevice.available ? "Apple Intelligence · Free on device" : "Epsilon engine · Offline")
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
                    if chat.draft.utf8.count > 2400 || chat.draft.count > 600 { Text("Limit: 600 characters and 2,400 UTF-8 bytes.") }
                    HStack {
                        if chat.busy {
                            ProgressView().controlSize(.small).accessibilityLabel("Preparing answer")
                            Button("Stop") { chat.stop() }
                        } else {
                            Button("Ask") { chat.ask(model) }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut(.return, modifiers: .command)
                                .disabled(!GMChat.validQuestion(chat.draft))
                            if chat.turns.last?.stale(model) == false {
                                Button("Retry") { chat.ask(model, retry: true) }
                                    .help("Repeat the last question at its original position")
                            }
                        }
                    }
                    ForEach(chat.turns.reversed()) { turn in
                        Divider()
                        Text(verbatim: turn.question).bold()
                            .accessibilityIdentifier("gm.question.\(turn.id.uuidString)")
                        Text(turn.position.label + (turn.stale(model) ? " · Board changed" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                            .help(turn.position.board.fen)
                        if let facts = turn.facts {
                            if !turn.blocks.isEmpty {
                                Text("\(turn.provider) · Selected from engine evidence").font(.caption.bold())
                                ForEach(turn.blocks.indices, id: \.self) { block(turn.blocks[$0]) }
                            }
                            if let status = turn.status {
                                Text(status).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("gm.status.\(turn.id.uuidString)")
                            }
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
        }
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

private struct GMOllamaPicker: View {
    @Bindable var chat: GMChat
    @State private var models = [GMOllama]()
    @State private var refresh = 0
    @State private var status = "Looking for local models…"

    var body: some View {
        VStack(alignment: .leading) {
            if !models.isEmpty {
                Picker("Model", selection: $chat.ollama) {
                    ForEach(models, id: \.self) { Text(verbatim: $0.name).tag(Optional($0)) }
                }
            }
            Text(status).font(.caption).fixedSize(horizontal: false, vertical: true)
            Button("Refresh local models") { refresh += 1 }
        }
        .disabled(chat.busy)
        .task(id: refresh) {
            do {
                let found = try await GMOllama.discover()
                try Task.checkCancellation()
                models = found
                if !found.contains(where: { $0 == chat.ollama }) { chat.ollama = found.first }
                status = found.isEmpty ? "Install a local chat model in Ollama. Using Epsilon." : "Local Ollama · This Mac"
            } catch {
                guard !Task.isCancelled else { return }
                models = []
                chat.ollama = nil
                status = "Start Ollama and refresh. Using Epsilon for now."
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
                    Button("Close preview") { shown = false }
                }.padding()
            }
    }

    private func cell(_ square: Int) -> some View {
        let piece = reference.board.board[square]
        let marked = reference.squares.contains(square)
        let dark = (Sq.rank(square) + Sq.file(square)).isMultiple(of: 2)
        return Text(piece?.glyph ?? " ").font(.system(size: 24))
            .foregroundStyle(piece?.color == .white ? Color.white : Color.black)
            .shadow(color: .black, radius: 1)
            .frame(width: 32, height: 32)
            .background(marked ? Color.orange : Color.gray.opacity(dark ? 0.9 : 0.45))
            .accessibilityLabel("\(Sq.name(square)), \(piece?.label ?? "empty")\(marked ? ", highlighted" : "")")
    }
}
#endif
