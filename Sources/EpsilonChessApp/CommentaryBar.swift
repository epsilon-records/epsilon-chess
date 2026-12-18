#if os(macOS)
import SwiftUI

struct CommentaryBar: View {
    let model: GameModel
    @State private var configuring = false

    var body: some View {
        let commentary = model.commentary
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Button("AI commentary", systemImage: "waveform") { configuring = true }
                    .disabled(!model.permitsCommentary)
                    .popover(isPresented: $configuring) { CommentarySetup(model: model) }
                if commentary.enabled {
                    Text(commentary.status).foregroundStyle(.secondary)
                    Spacer()
                    Button("Stop", systemImage: "stop.fill") { commentary.stop() }
                } else if !model.permitsCommentary {
                    Text("Untimed practice against the computer only").foregroundStyle(.secondary)
                }
            }
            if !commentary.caption.isEmpty {
                Text(commentary.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .onDisappear { commentary.stop() }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AI chess broadcaster").font(.headline)
            Text("For untimed solo practice only. Never use for competitive play or outside games.")
            Button("Start local captions · offline") {
                model.commentary.start()
                dismiss()
            }
            Divider()
            Text("Optional cloud voice for this game").bold()
            Text("OpenAI selects a script from move descriptions and Epsilon’s Procedure evidence. ElevenLabs checks the voice ID and reads the selected text. Both services may charge per move and retain data under your account terms. Keys stay in memory and go only to their respective providers.")
            SecureField("OpenAI API key", text: $openAI)
            TextField("OpenAI chat model", text: $llm)
            SecureField("ElevenLabs API key", text: $eleven)
            TextField("ElevenLabs premade voice ID", text: $voice)
                .onChange(of: voice) { licensed = false }
            Toggle("I have a license for this premade voice. No imitation or impersonation.", isOn: $licensed)
            let service = CommentaryCloud(openAI: openAI, eleven: eleven, model: llm, voice: voice, licensed: licensed)
            Button("Allow cloud requests and start AI voice") {
                guard let service, model.permitsCommentary else { return }
                model.commentary.start(service)
                dismiss()
            }
            .disabled(service == nil)
        }
        .disabled(!model.permitsCommentary)
        .padding()
        .frame(width: 390)
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
