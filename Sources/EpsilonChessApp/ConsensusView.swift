#if os(macOS)
import AppKit
import ChessCore
import SwiftUI

struct ConsensusView: View {
    let position: Position
    @Environment(\.dismiss) private var dismiss
    @State private var first = TournamentSelection(
        "Contents/MacOS/epsilon-engine",
        under: Bundle.main.bundleURL.deletingLastPathComponent(), prefix: Bundle.main.bundleURL.lastPathComponent)
    @State private var second: TournamentSelection?
    @State private var result: ConsensusComparison?
    @State private var running = false
    @State private var problem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Compare Engines").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("\(position.sideToMove.name) to move · Two rounds · One second per search")
            Text(position.fen).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            Text(
                "Choose two trusted local UCI programs. Compare launches both with your permissions and sends the displayed position and its move history."
            )
            .foregroundStyle(.secondary)
            engineRow("A", $first)
            engineRow("B", $second)
            HStack {
                Button("Compare") { running = true }.disabled(running || engines.count != 2)
                if running { ProgressView().controlSize(.small) }
                if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
            }
            Divider()
            if let result {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        round("First search", result.first)
                        round("Second search", result.second)
                        let matches = result.repeated
                        if matches.isEmpty {
                            Text("No engine returned a legal move in both rounds.")
                        } else {
                            Text(
                                "Stability · \(matches.values.filter { $0 }.count) of \(matches.count) repeated their move."
                            ).bold()
                        }
                        Text(
                            "Scores are in pawns for White. W/D/L gives White wins, draws and losses per 1,000 as estimated by each engine. Mate distances refer to the side to move. Estimates can differ in calibration."
                        )
                        .foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 640, height: 610)
        .task(id: running) {
            guard running else { return }
            defer { running = false }
            result = nil
            let inputs = engines
            guard inputs.count == 2 else { problem = "Check both executable paths."; return }
            result = try? await ConsensusComparison.run(
                position: position, engines: inputs,
                limits: SearchLimits(maxDepth: 64, timeLimit: 1))
        }
    }

    private var engines: [UCIConsensusEngine] {
        guard let a = first?.launchPath, let b = second?.launchPath else { return [] }
        let pair = [
            UCIConsensusEngine(id: "A", executable: URL(fileURLWithPath: a), timeout: 5),
            UCIConsensusEngine(id: "B", executable: URL(fileURLWithPath: b), timeout: 5),
        ]
        return pair[0].executable == pair[1].executable ? [] : pair
    }

    private func engineRow(_ id: String, _ path: Binding<TournamentSelection?>) -> some View {
        HStack {
            Button("Choose engine " + id + "…") {
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = false
                guard panel.runModal() == .OK, let url = panel.url else { return }
                let candidate = TournamentSelection(manual: url.path)
                result = nil
                path.wrappedValue = candidate.launchPath == nil ? nil : candidate
                if candidate.launchPath == nil {
                    problem = "Choose an executable file."
                } else if first != nil && second != nil && engines.isEmpty {
                    problem = "Choose two distinct engines."
                } else {
                    problem = ""
                }
            }.disabled(running)
            Text(path.wrappedValue?.path ?? "No engine selected")
                .lineLimit(1).truncationMode(.middle).help(path.wrappedValue?.path ?? "")
        }
    }

    private func round(_ title: String, _ analysis: EngineConsensus) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            ForEach(["A", "B"], id: \.self) { id in
                if let vote = analysis.opinions.first(where: { $0.engineID == id }) {
                    HStack {
                        Text(id + " · " + position.san(vote.move)).bold()
                        if let score = analysis.whiteScores[id] {
                            Text(String(format: "%+.2f", score))
                        } else if let mate = vote.evaluation {
                            Text(mate)
                        }
                        if let wdl = analysis.whiteWDL[id] {
                            Text("W/D/L   \(wdl.wins) / \(wdl.draws) / \(wdl.losses)")
                        }
                    }.monospacedDigit()
                } else {
                    Text(id + " · No legal response before deadline")
                }
            }
            if let agreement = analysis.agreement {
                Text(agreement == 1 ? "Same move" : "Different moves")
            }
            if let spread = analysis.whiteScoreSpread {
                Text(String(format: "Score spread · %.2f pawns", spread))
            }
        }
    }
}
#endif
