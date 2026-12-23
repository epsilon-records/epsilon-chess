#if os(macOS)
import SwiftUI
import ChessCore

struct PracticeView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("practice.lesson.v1") private var lessonID = "Fork"
    @State private var session: PracticeSession?
    @State private var selected: Int?
    @State private var promotions: [Move] = []
    @State private var feedback = ""
    @State private var hint = false
    private let settings = AppSettings.shared
    private let store = PracticeStore(defaults: .standard)

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Chess Practice").font(.title2.bold())
                Spacer()
                Picker("Lesson", selection: $lessonID) {
                    ForEach(PracticeLesson.catalog) { lesson in
                        Text((lesson.endgame ? "Endgame · " : "Tactics · ") + lesson.id).tag(lesson.id)
                    }
                }.frame(width: 290)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if let session {
                HStack(alignment: .top, spacing: 18) {
                    board(session)
                    details(session).frame(width: 254, alignment: .leading)
                }
            } else {
                Text("This line could not be verified. Choose another lesson.")
            }
        }
        .padding(18)
        .frame(width: 730, height: 520, alignment: .top)
        .onChange(of: lessonID, initial: true) { _, _ in load() }
    }

    private func board(_ session: PracticeSession) -> some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<8, id: \.self) { row in
                GridRow {
                    ForEach(0..<8, id: \.self) { file in
                        square((7 - row) * 8 + file, session)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .disabled(session.solved)
    }

    private func square(_ index: Int, _ session: PracticeSession) -> some View {
        let piece = session.position.board[index]
        let light = (Sq.file(index) + Sq.rank(index)) % 2 == 1
        let target = session.position.legalMoves().contains { $0.from == selected && $0.to == index }
        return Button {
            tap(index, session)
        } label: {
            ZStack {
                (light ? settings.boardTheme.light : settings.boardTheme.dark)
                if let piece {
                    PieceView(piece: piece, style: settings.pieceStyle, size: 52)
                }
                if selected == index || target {
                    Rectangle().strokeBorder(selected == index ? Color.accentColor : Color.orange, lineWidth: 3)
                }
                if Sq.file(index) == 0 || Sq.rank(index) == 0 {
                    Text(Sq.name(index)).font(.system(size: 9, weight: .bold))
                        .foregroundStyle(light ? Color.black : Color.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(2)
                }
            }.frame(width: 52, height: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Sq.name(index) + ", " + (piece?.label ?? "empty"))
        .accessibilityValue(selected == index ? "Selected" : (target ? "Legal destination" : ""))
    }

    private func details(_ session: PracticeSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(session.solved ? "Solved" : session.position.sideToMove.name + " to move").font(.title.bold())
            Text(session.lesson.objective).font(.headline)
            if session.solved {
                Text(session.lesson.explanation)
                Button("Practice again") { load(restart: true) }
            } else {
                Text("Select a piece and its destination. Replies follow a teaching line.")
                    .foregroundStyle(.secondary)
                if !promotions.isEmpty {
                    PickerMenu(moves: promotions, position: session.position, submit: submit)
                }
                Text(feedback).accessibilityAddTraits(.updatesFrequently)
                if hint {
                    Text(
                        session.progress.ply == 0
                            ? session.lesson.hint
                            : "Start on " + String(session.lesson.line[session.progress.ply].prefix(2)) + ".")
                } else {
                    Button("Show hint") { hint = true }
                }
            }
            Spacer()
            Divider()
            Text("Lesson accuracy").font(.headline)
            Text("\(session.progress.correct) of \(session.progress.attempts) correct")
            if let accuracy = session.progress.accuracy {
                ProgressView(value: Double(accuracy), total: 100).accessibilityLabel("Accuracy")
                Text("\(accuracy)% · Saved on this Mac").foregroundStyle(.secondary)
            }
        }.frame(height: 416, alignment: .top)
    }

    private func tap(_ square: Int, _ current: PracticeSession) {
        promotions = []
        if current.position.board[square]?.color == current.position.sideToMove {
            selected = square == selected ? nil : square
            return
        }
        guard let from = selected else { return }
        let moves = current.position.legalMoves().filter { $0.from == from && $0.to == square }
        if moves.count > 1 {
            promotions = moves
        } else if let move = moves.first {
            submit(move)
        } else {
            feedback = "That move is illegal. Try another square."
        }
    }

    private func submit(_ move: Move) {
        guard var current = session else { return }
        selected = nil
        promotions = []
        switch current.submit(move) {
        case .illegal: return
        case .retry: feedback = "Legal, but outside this line. Try again."
        case .reply(let move):
            hint = false
            feedback = "Correct. The reply is " + move + "."
        case .complete: feedback = ""
        }
        session = current
        store.save(current)
    }

    private func load(restart: Bool = false) {
        selected = nil
        promotions = []
        hint = false
        feedback = ""
        guard let lesson = PracticeLesson.catalog.first(where: { $0.id == lessonID }) else {
            session = nil
            return
        }
        session = store.load(lesson, restart: restart)
    }
}

struct PracticeStore {
    let defaults: UserDefaults

    private func key(_ lesson: PracticeLesson) -> String { "practice.v1." + lesson.id }

    func save(_ current: PracticeSession) {
        if let data = try? JSONEncoder().encode(current.progress) {
            defaults.set(data, forKey: key(current.lesson))
        }
    }

    func load(_ lesson: PracticeLesson, restart: Bool = false) -> PracticeSession? {
        let name = key(lesson)
        if restart { defaults.removeObject(forKey: name) }
        if let data = defaults.data(forKey: name),
            let progress = try? JSONDecoder().decode(PracticeProgress.self, from: data),
            let restored = PracticeSession(lesson, progress: progress)
        {
            return restored
        }
        return PracticeSession(lesson)
    }
}

private struct PickerMenu: View {
    let moves: [Move]
    let position: Position
    let submit: (Move) -> Void
    var body: some View {
        Menu("Promote to…") {
            ForEach(moves, id: \.self) { move in
                Button(position.san(move)) { submit(move) }
            }
        }
    }
}
#endif
