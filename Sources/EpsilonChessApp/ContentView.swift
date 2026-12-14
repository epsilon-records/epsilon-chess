import ChessCore
import SwiftUI

private enum EpsilonPalette {
    static let background = Color(red: 0.045, green: 0.052, blue: 0.065)
    static let panel = Color(red: 0.085, green: 0.095, blue: 0.112)
    static let elevated = Color(red: 0.12, green: 0.13, blue: 0.15)
    static let amber = Color(red: 0.96, green: 0.68, blue: 0.22)
    static let muted = Color(red: 0.56, green: 0.59, blue: 0.64)
}

struct ContentView: View {
    @Bindable var model: GameModel
    @Bindable private var settings = AppSettings.shared
    @State private var showingSettings = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        VStack(spacing: 0) {
            header
            if horizontalSizeClass == .compact {
                ScrollView {
                    VStack(spacing: 14) {
                        VStack(spacing: 12) {
                            playerStrip
                            openingLineBanner
                            BoardView(model: model).frame(maxWidth: 560)
                            boardToolbar
                        }
                        .padding(12)
                        .background(EpsilonPalette.panel, in: RoundedRectangle(cornerRadius: 18))
                        SidePanel(model: model).frame(minHeight: 360)
                    }
                    .padding(12)
                }
            } else {
                HStack(alignment: .top, spacing: 22) {
                    VStack(spacing: 14) {
                        playerStrip
                        openingLineBanner
                        BoardView(model: model)
                            .frame(maxWidth: 760, maxHeight: .infinity)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        boardToolbar
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(EpsilonPalette.panel, in: RoundedRectangle(cornerRadius: 22))
                    SidePanel(model: model).frame(width: 330)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
            }
        }
        .background(EpsilonPalette.background.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingSettings) {
            SettingsView(settings: AppSettings.shared)
        }
        .confirmationDialog(
            "Promote to",
            isPresented: Binding(
                get: { model.promotionChoices != nil },
                set: { if !$0 { model.promotionChoices = nil } }
            )
        ) {
            ForEach(model.promotionChoices ?? [], id: \.self) { move in
                Button(move.promotion?.name.capitalized ?? "Queen") { model.choosePromotion(move) }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 11).fill(EpsilonPalette.amber.opacity(0.14))
                Image(systemName: "chess.king.fill")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(EpsilonPalette.amber)
            }
            .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text("EPSILON").font(.system(size: 16, weight: .black, design: .rounded)).tracking(2.6)
                Text("CHESS").font(.system(size: 10, weight: .semibold)).tracking(3.2).foregroundStyle(EpsilonPalette.amber)
            }
            Rectangle().fill(.white.opacity(0.10)).frame(width: 1, height: 30).padding(.horizontal, 8)
            VStack(alignment: .leading, spacing: 3) {
                Text("PLAY  /  ANALYZE  /  IMPROVE")
                    .font(.system(size: 10, weight: .bold)).tracking(1.7)
                Text(model.status).font(.system(size: 12)).foregroundStyle(EpsilonPalette.muted)
            }
            Spacer()
            HStack(spacing: 8) {
                Circle().fill(model.isThinking ? EpsilonPalette.amber : Color.green).frame(width: 7, height: 7)
                Text(model.isThinking ? "ENGINE THINKING" : "ENGINE READY")
                    .font(.system(size: 9, weight: .bold)).tracking(1.1).foregroundStyle(EpsilonPalette.muted)
            }
            Button { showingSettings = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(EpsilonPalette.elevated, in: RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 15)
        .background(EpsilonPalette.background)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
    }

    private var playerStrip: some View {
        HStack(spacing: 12) {
            playerBadge(color: model.whiteAtBottom ? .white : .black, name: model.whiteAtBottom ? "YOU" : "EPSILON ENGINE", subtitle: model.whiteAtBottom ? "WHITE · HUMAN" : "WHITE · ENGINE")
            Spacer()
            VStack(spacing: 2) {
                Text("VS").font(.system(size: 9, weight: .black)).tracking(2).foregroundStyle(EpsilonPalette.amber)
                Text(model.result == nil ? "LIVE MATCH" : "GAME OVER")
                    .font(.system(size: 8, weight: .bold)).tracking(1.2).foregroundStyle(EpsilonPalette.muted)
            }
            Spacer()
            playerBadge(color: model.whiteAtBottom ? .black : .white, name: model.whiteAtBottom ? "EPSILON ENGINE" : "YOU", subtitle: model.whiteAtBottom ? "BLACK · ENGINE" : "BLACK · HUMAN")
        }
        .padding(.horizontal, 5)
    }

    private var openingLineBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "book.closed.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(EpsilonPalette.amber)
            VStack(alignment: .leading, spacing: 3) {
                Text("OPENING LINE")
                    .font(.system(size: 8, weight: .bold))
                    .tracking(1.5)
                    .foregroundStyle(EpsilonPalette.muted)
                if let opening = model.record.opening {
                    Text(opening.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("ECO \(opening.eco)")
                        .font(.system(size: 8, weight: .medium, design: .monospaced))
                        .foregroundStyle(EpsilonPalette.amber)
                } else {
                    Text(model.record.sanMoves.isEmpty ? "Awaiting first moves" : "Unclassified opening")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(EpsilonPalette.muted)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(EpsilonPalette.elevated.opacity(0.75), in: RoundedRectangle(cornerRadius: 11))
        .accessibilityElement(children: .combine)
    }

    private func playerBadge(color: PieceColor, name: String, subtitle: String) -> some View {
        HStack(spacing: 9) {
            ZStack {
                Circle().fill(color == .white ? Color.white.opacity(0.12) : Color.black.opacity(0.55))
                    .overlay(Circle().stroke(.white.opacity(0.14), lineWidth: 1))
                Image(systemName: "person.fill").font(.system(size: 13)).foregroundStyle(color == .white ? .white : EpsilonPalette.amber)
            }.frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 10, weight: .bold)).tracking(0.7)
                Text(subtitle).font(.system(size: 8, weight: .medium)).tracking(1).foregroundStyle(EpsilonPalette.muted)
            }
        }
    }

    private var boardToolbar: some View {
        Group {
            if horizontalSizeClass == .compact {
                ScrollView(.horizontal, showsIndicators: false) { toolbarControls }
            } else {
                toolbarControls
            }
        }
    }

    private var toolbarControls: some View {
        HStack(spacing: 9) {
            Menu {
                Button("Play as White") { model.newGame(as: .white) }
                Button("Play as Black") { model.newGame(as: .black) }
                Divider()
                TimeControlPicker(model: model)
            } label: { toolbarButton("plus", title: "NEW GAME", prominent: true) }
            Button { model.undo() } label: { toolbarButton("arrow.uturn.backward", title: "TAKE BACK") }
                .disabled(!model.canUndo)
            Button { model.requestHint() } label: { toolbarButton("lightbulb", title: "HINT") }
                .disabled(!model.isHumanTurn)
            Button { model.flipped.toggle() } label: { toolbarButton("arrow.up.arrow.down", title: "FLIP") }
            if let move = model.pendingMove {
                HStack(spacing: 6) {
                    Text("Confirm \(Sq.name(move.from)) → \(Sq.name(move.to))").font(.system(size: 9, weight: .semibold))
                    Button("Play") { model.confirmPendingMove() }.font(.system(size: 9, weight: .bold))
                    Button("Cancel") { model.cancelPendingMove() }.font(.system(size: 9, weight: .medium))
                }.padding(.horizontal, 10).padding(.vertical, 7).background(EpsilonPalette.amber.opacity(0.13), in: Capsule())
            } else if let move = model.premove {
                HStack(spacing: 6) {
                    Text("PREMOVE  \(Sq.name(move.from)) → \(Sq.name(move.to))").font(.system(size: 9, weight: .bold)).tracking(0.7).foregroundStyle(EpsilonPalette.amber)
                    Button("×") { model.cancelPremove() }.font(.system(size: 11, weight: .bold))
                }
            }
            Spacer(minLength: 4)
            Menu {
                Picker("Board perspective", selection: $settings.boardPerspective) {
                    ForEach(BoardPerspective.allCases) { mode in
                        Text(mode.name).tag(mode)
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "cube.transparent")
                    Text(AppSettings.shared.boardPerspective.name.uppercased())
                        .font(.system(size: 9, weight: .bold)).tracking(0.8)
                }
                .foregroundStyle(EpsilonPalette.amber)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(EpsilonPalette.amber.opacity(0.10), in: Capsule())
            }
        }
    }

    private func toolbarButton(_ icon: String, title: String, prominent: Bool = false) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            Text(title).font(.system(size: 9, weight: .bold)).tracking(0.7)
        }
        .foregroundStyle(prominent ? EpsilonPalette.background : .white.opacity(0.82))
        .padding(.horizontal, 11).padding(.vertical, 10)
        .background(prominent ? EpsilonPalette.amber : EpsilonPalette.elevated, in: Capsule())
    }
}

struct SidePanel: View {
    let model: GameModel
    @State private var confirmingResign = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("MATCH CENTER").font(.system(size: 9, weight: .bold)).tracking(1.8).foregroundStyle(EpsilonPalette.amber)
                    Text("Game analysis").font(.system(size: 20, weight: .semibold, design: .rounded))
                }
                Spacer()
                Image(systemName: "waveform.path.ecg").foregroundStyle(EpsilonPalette.amber).font(.system(size: 18))
            }

            if model.timeControl != nil {
                VStack(spacing: 8) {
                    let top: PieceColor = model.whiteAtBottom ? .black : .white
                    ClockView(model: model, color: top, title: top == model.humanColor ? "You" : "Epsilon")
                    ClockView(model: model, color: top.opposite, title: top.opposite == model.humanColor ? "You" : "Epsilon")
                    Text(model.timeControl.map { "\($0.category) · \($0.label)" } ?? "")
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(EpsilonPalette.muted)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }

            HStack(spacing: 8) {
                Button("Offer Draw") { model.offerDraw() }
                    .disabled(!model.canOfferDraw)
                Button(role: .destructive) {
                    if AppSettings.shared.confirmResign { confirmingResign = true } else { model.resign() }
                } label: { Text("Resign") }
                .disabled(!model.canResign)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .confirmationDialog("Resign this game?", isPresented: $confirmingResign) {
                Button("Resign", role: .destructive) { model.resign() }
            } message: {
                Text(model.timeControl == nil ? "You can take it back with Take Back." : "In a timed game a resignation cannot be taken back.")
            }

            Rectangle().fill(.white.opacity(0.09)).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let hint = model.hint { DecisionView(title: "Your best move", decision: hint) }
                    if let decision = model.lastDecision, AppSettings.shared.showExplanations {
                        DecisionView(title: "Engine decision · \(decision.san)", decision: decision)
                    } else if model.hint == nil, AppSettings.shared.showExplanations {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("ENGINE INSIGHT").font(.system(size: 9, weight: .bold)).tracking(1.4).foregroundStyle(EpsilonPalette.amber)
                            Text("The engine's reasoning and principal variation will appear here after it moves. Request a hint to explore your position.")
                                .font(.system(size: 11)).foregroundStyle(EpsilonPalette.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
                        .background(EpsilonPalette.elevated, in: RoundedRectangle(cornerRadius: 13))
                    }
                    MoveList(sanMoves: model.record.sanMoves)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(EpsilonPalette.panel, in: RoundedRectangle(cornerRadius: 22))
    }
}

struct DecisionView: View {
    let title: String
    let decision: Decision

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) {
                Text(decision.source.label)
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(EpsilonPalette.amber.opacity(0.16), in: Capsule())
                    .foregroundStyle(EpsilonPalette.amber)
                Text(decision.summary).font(.system(size: 11))
            }
            if !decision.line.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("LINE").font(.system(size: 8, weight: .bold)).foregroundStyle(EpsilonPalette.muted)
                    Text(decision.line).font(.system(size: 10, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                    if let evaluation = decision.evaluation {
                        Text(evaluation).font(.system(size: 9, design: .monospaced)).foregroundStyle(EpsilonPalette.amber)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(decision.notes) { note in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(note.step.rawValue)")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .frame(width: 19, height: 19)
                            .background(note.decisive ? EpsilonPalette.amber : Color.white.opacity(0.10), in: Circle())
                            .foregroundStyle(note.decisive ? EpsilonPalette.background : .white)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.step.title).font(.system(size: 10, weight: .semibold))
                            Text(note.text).font(.system(size: 10)).foregroundStyle(EpsilonPalette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(13)
        .background(EpsilonPalette.elevated, in: RoundedRectangle(cornerRadius: 13))
    }
}

struct MoveList: View {
    let sanMoves: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("MOVE HISTORY").font(.system(size: 9, weight: .bold)).tracking(1.4).foregroundStyle(EpsilonPalette.amber)
                Spacer()
                Text("\(sanMoves.count) PLY").font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundStyle(EpsilonPalette.muted)
            }
            if sanMoves.isEmpty {
                Text("The opening move is yours.").font(.system(size: 11)).foregroundStyle(EpsilonPalette.muted)
                    .padding(.vertical, 10)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    ForEach(0..<((sanMoves.count + 1) / 2), id: \.self) { i in
                        GridRow {
                            Text(String(format: "%02d", i + 1)).foregroundStyle(EpsilonPalette.muted)
                            Text(sanMoves[2 * i]).foregroundStyle(.white)
                            Text(2 * i + 1 < sanMoves.count ? sanMoves[2 * i + 1] : "").foregroundStyle(EpsilonPalette.muted)
                        }
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                    }
                }
            }
        }
        .padding(13)
        .background(EpsilonPalette.elevated, in: RoundedRectangle(cornerRadius: 13))
    }
}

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

struct ClockView: View {
    let model: GameModel
    let color: PieceColor
    let title: String
    var body: some View {
        let left = model.timeLeft(color) ?? 0
        let running = model.clockRunning(color)
        HStack(spacing: 8) {
            Circle().fill(color == .white ? Color.white : Color.black)
                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1)).frame(width: 8, height: 8)
            Text(title).font(.system(size: 10, weight: .medium))
            Spacer()
            Text(Self.format(left))
                .font(.system(size: 18, weight: .semibold, design: .monospaced))
                .foregroundStyle(left < 10 && running ? .red : .white)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(running ? EpsilonPalette.amber.opacity(0.13) : EpsilonPalette.elevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            if running { Capsule().fill(EpsilonPalette.amber).frame(width: 3).padding(.vertical, 7) }
        }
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
