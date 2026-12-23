#if os(macOS)
import ChessCore
import SwiftUI

struct GMPanel: View {
    let model: GameModel

    var body: some View {
        @Bindable var chat = model.gm
        if model.permitsGM {
            DisclosureGroup(isExpanded: $chat.expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    if chat.busy {
                        HStack {
                            ProgressView().controlSize(.small).accessibilityLabel("Reviewing position")
                            Button("Stop") { chat.stop() }
                        }
                    } else {
                        Button("Review Position") { chat.review(model) }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                    ForEach(chat.turns.reversed()) { turn in
                        Divider()
                        Text(turn.position.label + (turn.stale(model) ? " · Board changed" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                            .help(turn.position.board.fen)
                        if let facts = turn.facts {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Epsilon · \(turn.position.perspective.name) · \(facts.score ?? "No score")").font(
                                    .caption.bold())
                                if !facts.engineReferences.isEmpty {
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 60))], alignment: .leading) {
                                        ForEach(facts.engineReferences) { GMPreview(reference: $0) }
                                    }
                                }
                                Text(verbatim: facts.explanation)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("gm.review.\(turn.id.uuidString)")
                            }
                            .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        } else if let status = turn.status {
                            Text(status)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            } label: {
                Label("Ask the GM", systemImage: "bubble.left.and.bubble.right").font(.headline)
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
