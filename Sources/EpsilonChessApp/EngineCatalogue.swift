#if os(macOS)
import SwiftUI

struct EngineCatalogue: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var draft: EngineMatchSettings
    @State private var probe = EngineProbe()
    @State private var selected = AppSettings.shared.externalEnginePath

    var body: some View {
        VStack {
            Form {
                StockfishInstall(path: $selected)
                Section("Other engines · manual installation") {
                    Text(
                        "Open an official release, check the file’s SHA-256, then choose the extracted executable below."
                    )
                    #if arch(arm64)
                    release(
                        "Reckless 0.9 · AGPLv3", "codedeliveryservice/Reckless", "v0.9.0", "reckless-macos",
                        "b50eeea3519e7da0e583a255d9d9f86096c513384818e7f01b983c14026a6a0b")
                    release(
                        "Rudim 3.0.5 · GPLv3", "znxftw/rudim", "v3.0.5", "osx-arm64.zip",
                        "ba1cbc7063b8b4ff50889eba9070097bbfe3418af2fdd7bccd055787d7599197")
                    #else
                    release(
                        "Rudim 3.0.5 · GPLv3 · requires AVX2", "znxftw/rudim", "v3.0.5", "osx-x64-avx2.zip",
                        "b7629344502966a8f2ca6d4208065f3e9228f3f3b38b48551bf38e2d54673c5f")
                    #endif
                }
                EngineFileRow(title: "match engine", path: $selected, probe: probe)
            }.formStyle(.grouped)
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Group {
                    Button("Use for White") {
                        draft.firstEngine.selectExternal(selected); dismiss()
                    }
                    Button("Use for Black") {
                        draft.secondEngine.selectExternal(selected); dismiss()
                    }
                }.disabled(!probe.canAssign(selected))
            }.padding()
        }.frame(width: 520, height: 560)
    }

    private func release(_ title: String, _ repository: String, _ version: String, _ file: String, _ hash: String)
        -> some View
    {
        VStack(alignment: .leading) {
            Link(title, destination: URL(string: "https://github.com/\(repository)/releases/tag/\(version)")!)
            Text(file)
            Text(hash).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension EngineMatchSide {
    mutating func selectExternal(_ path: String) {
        use(path)
        choice = .external
    }
}
#endif
