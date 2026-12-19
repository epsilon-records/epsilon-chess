#if os(macOS)
import SwiftUI

struct CommentaryBar: View {
    let model: GameModel
    @Binding var configuring: Bool
    @AppStorage("automaticCommentary") private var automatic: Bool?

    var body: some View {
        let commentary = model.commentary
        VStack(alignment: .leading, spacing: 3) {
            if automatic == nil {
                Text("Speak key moments in casual games? Offline and free.")
                HStack {
                    Button("Speak") { commentary.chooseAutomatic(true) }
                    Button("Stay silent") { commentary.chooseAutomatic(false) }
                }
            }
            HStack {
                Button { configuring = true } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Voice settings", systemImage: "speaker.wave.2").fixedSize()
                        Image(systemName: "speaker.wave.2")
                    }
                }
                .help("Voice settings")
                .accessibilityLabel("Voice settings")
                .disabled(!model.permitsCommentary)
                .popover(isPresented: $configuring) { CommentarySetup(model: model) }
                if commentary.enabled {
                    Spacer()
                    Button("Stop", systemImage: "stop.fill") { commentary.stop() }.fixedSize()
                }
            }
            if commentary.enabled {
                Text(commentary.status).foregroundStyle(.secondary)
            }
            if !commentary.caption.isEmpty {
                Text(commentary.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 15))
        .onAppear { if model.permitsCommentary { commentary.startIfAutomatic() } }
    }
}

private struct CommentarySetup: View {
    let model: GameModel
    @Environment(\.dismiss) private var dismiss
    @State private var openAI = ""
    @State private var eleven = ""
    @State private var voice = ""
    @State private var llm = "gpt-4.1"
    @State private var licensed = false
    @AppStorage("automaticCommentary") private var automatic = false
    @AppStorage("commentaryFrequency") private var frequency = CommentaryFrequency.balanced

    var body: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            Text("Casual commentary").font(.headline)
            Toggle("Speak offline in future games", isOn: $automatic)
            Picker("Frequency", selection: $frequency) {
                ForEach(CommentaryFrequency.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Text("This game").bold()
            Button("Speak offline") {
                if model.commentary.needsChoice { automatic = false }
                model.commentary.start()
                dismiss()
            }
            Button("Captions only") {
                if model.commentary.needsChoice { automatic = false }
                model.commentary.start(speak: false)
                dismiss()
            }
            Divider()
            Text("Optional cloud voice for this game").bold()
            Text("OpenAI chooses a local script about the last move. ElevenLabs checks the voice ID and reads the selected text. Both services may charge per move and retain data under your account terms. Keys stay in memory and go only to their respective providers.")
            SecureField("OpenAI API key", text: $openAI)
            TextField("OpenAI chat model", text: $llm)
            SecureField("ElevenLabs API key", text: $eleven)
            TextField("ElevenLabs premade voice ID", text: $voice)
                .onChange(of: voice) { licensed = false }
            Toggle("I have a license for this premade voice. No imitation or impersonation.", isOn: $licensed)
            let service = CommentaryCloud(openAI: openAI, eleven: eleven, model: llm, voice: voice, licensed: licensed)
            Button("Allow cloud requests and start AI voice") {
                guard let service, model.permitsCommentary else { return }
                if model.commentary.needsChoice { automatic = false }
                model.commentary.start(service)
                dismiss()
            }
            .disabled(service == nil)
          }
          .padding()
        }
        .disabled(!model.permitsCommentary)
        .frame(width: 390, height: 480)
    }
}
#endif
