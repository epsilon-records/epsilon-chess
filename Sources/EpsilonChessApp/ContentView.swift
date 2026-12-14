import ChessCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: GameModel

    var body: some View {
        HStack(spacing: 0) {
            BoardView(model: model)
                .padding(24)
                .frame(minWidth: 520)
            Divider()
            SidePanel(model: model)
                .frame(width: 360)
        }
        .confirmationDialog(
            "Promote to",
            isPresented: Binding(
                get: { model.promotionChoices != nil },
                set: { if !$0 { model.promotionChoices = nil } }
            )
        ) {
            ForEach(model.promotionChoices ?? [], id: \.self) { move in
                Button(move.promotion?.name.capitalized ?? "Queen") { model.play(move) }
            }
        }
    }
}

struct SidePanel: View {
    let model: GameModel
    @State private var confirmingResign = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Epsilon Chess")
                    .font(.title2.weight(.semibold))
                Text(model.status)
                    .font(.headline)
                    .foregroundStyle(model.result == nil ? Color.secondary : Color.accentColor)
            }

            if let tc = model.timeControl {
                VStack(spacing: 6) {
                    // The clock nearest each side of the board, top first.
                    let top: PieceColor = model.whiteAtBottom ? .black : .white
                    ClockView(model: model, color: top, title: top == model.humanColor ? "You" : "Computer")
                    ClockView(model: model, color: top.opposite, title: top.opposite == model.humanColor ? "You" : "Computer")
                    Text("\(tc.category) \(tc.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }

            HStack {
                Menu("New Game") {
                    Button("Play as White") { model.newGame(as: .white) }
                    Button("Play as Black") { model.newGame(as: .black) }
                    Divider()
                    TimeControlPicker(model: model)
                }
                .fixedSize()
                Button("Take Back") { model.undo() }
                    .disabled(!model.canUndo)
                Button("Hint") { model.requestHint() }
                    .disabled(!model.isHumanTurn)
                Button {
                    model.flipped.toggle()
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .help("Flip board")
                .accessibilityLabel("Flip board")
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .help("Settings")
                .accessibilityLabel("Settings")
            }

            HStack {
                Button("Offer Draw") { model.offerDraw() }
                    .disabled(!model.canOfferDraw)
                    .help("The computer accepts if it stands worse, or if the game is level after move 30.")
                Button("Resign", role: .destructive) {
                    if AppSettings.shared.confirmResign { confirmingResign = true } else { model.resign() }
                }
                    .disabled(!model.canResign)
            }
            .confirmationDialog("Resign this game?", isPresented: $confirmingResign) {
                Button("Resign", role: .destructive) { model.resign() }
            } message: {
                Text(model.timeControl == nil
                     ? "You can take it back with Take Back."
                     : "In a timed game a resignation cannot be taken back.")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let hint = model.hint {
                        DecisionView(title: "Hint for you", decision: hint)
                    }
                    if let decision = model.lastDecision, AppSettings.shared.showExplanations {
                        DecisionView(title: "Why the computer played \(decision.san)", decision: decision)
                    } else if model.hint == nil, AppSettings.shared.showExplanations {
                        Text("After each computer move, this panel shows the seven steps of the procedure and which one decided the move. Ask for a hint to see the procedure run for your side.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    MoveList(sanMoves: model.record.sanMoves, opening: model.record.opening)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
    }
}

struct DecisionView: View {
    let title: String
    let decision: Decision

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            HStack(spacing: 8) {
                Text(decision.source.label)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                Text(decision.summary)
                    .font(.callout)
            }
            if !decision.line.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Line")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(decision.line)
                        .font(.callout.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                    if let evaluation = decision.evaluation {
                        Text(evaluation)
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(decision.notes) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(note.step.rawValue)")
                            .font(.caption.monospacedDigit().weight(.bold))
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(note.decisive ? Color.accentColor : Color.secondary.opacity(0.2)))
                            .foregroundStyle(note.decisive ? Color.white : Color.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.step.title)
                                .font(.callout.weight(.semibold))
                            Text(note.text)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
    }
}

struct MoveList: View {
    let sanMoves: [String]
    let opening: Opening?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Moves")
                .font(.headline)
            if let opening {
                Text("\(opening.eco) \(opening.name)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if sanMoves.isEmpty {
                Text("No moves yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    ForEach(0..<((sanMoves.count + 1) / 2), id: \.self) { i in
                        GridRow {
                            Text("\(i + 1).")
                                .foregroundStyle(.secondary)
                            Text(sanMoves[2 * i])
                            Text(2 * i + 1 < sanMoves.count ? sanMoves[2 * i + 1] : "")
                        }
                        .font(.callout.monospacedDigit())
                    }
                }
            }
        }
    }
}

/// The time control picker for the next game, in the New Game menu.
struct TimeControlPicker: View {
    @Bindable var model: GameModel

    var body: some View {
        Picker("Time Control (next game)", selection: $model.preferredTimeControl) {
            Text("Untimed").tag(TimeControl?.none)
            ForEach(TimeControl.presets, id: \.self) { tc in
                Text("\(tc.category) \(tc.label)").tag(TimeControl?.some(tc))
            }
        }
    }
}

/// One player's clock: minutes and seconds, tenths under ten seconds, highlighted while running.
struct ClockView: View {
    let model: GameModel
    let color: PieceColor
    let title: String

    var body: some View {
        let left = model.timeLeft(color) ?? 0
        let running = model.clockRunning(color)
        HStack {
            Circle()
                .fill(color == .white ? Color.white : Color.black)
                .overlay(Circle().stroke(Color.secondary, lineWidth: 1))
                .frame(width: 10, height: 10)
            Text(title)
                .font(.callout)
            Spacer()
            Text(Self.format(left))
                .font(.system(size: 22, weight: .semibold, design: .monospaced))
                .foregroundStyle(left < 10 && running ? Color.red : Color.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(running ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) clock, \(Self.format(left))")
    }

    static func format(_ seconds: Double) -> String {
        let s = max(0, seconds)
        if s < 10 { return String(format: "0:%04.1f", s) }
        let whole = Int(s.rounded(.down))
        return whole >= 3600
            ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
