#if os(macOS)
import SwiftUI
import AppKit

struct StorageWarning: View {
    let storage: GameStorage

    var body: some View {
        if !storage.blocked.isEmpty || storage.needsRestart {
            HStack {
                Label("Game saving paused", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text(storage.blocked.isEmpty
                     ? "Storage changed. Current play is not being saved. Save it as PGN and reopen the app."
                     : "Unreadable or unsupported data preserved. Current play is not being saved. Export before resetting.")
                ForEach(GameStorage.Slot.allCases, id: \.self) { slot in
                    if storage.blocked.contains(slot) {
                        Button("Export \(slot.rawValue)…") { recover(slot) }
                    }
                }
            }.padding(6)
        }
    }

    private func recover(_ slot: GameStorage.Slot) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(slot.rawValue)-\(UUID().uuidString).bin"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try storage.export(slot, to: url)
            let alert = NSAlert()
            alert.messageText = "Verified copy of \(slot.rawValue) saved."
            alert.informativeText = "Keep the original to retry with a compatible app, or remove this entire slot and relaunch to start it empty. Keep the exported backup."
            alert.addButton(withTitle: "Keep original")
            alert.addButton(withTitle: "Reset \(slot.rawValue)").hasDestructiveAction = true
            if alert.runModal() == .alertSecondButtonReturn {
                try storage.resetAfterExport(slot, url: url)
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}
#endif
