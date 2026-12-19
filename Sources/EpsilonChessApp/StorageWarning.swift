#if os(macOS)
import SwiftUI
import AppKit

struct StorageWarning: View {
    let storage: GameStorage

    var body: some View {
        if let error = storage.recoveryError {
            Text("Game saving paused. Recovery file error: " + error + " Export current play as PGN and reopen the app to retry.")
        } else if !storage.blocked.isEmpty || storage.needsRestart {
            HStack {
                Label("Game saving paused", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text(storage.blocked.isEmpty
                     ? "Storage changed. Current play is not being saved. Save it as PGN and reopen the app."
                     : "Unreadable or unsupported data preserved. Current play is not being saved. Export before resetting.")
                if storage.blocked == [.recovery], !storage.needsRestart {
                    Button("Use recovery file…") { useRecovery() }
                }
                ForEach(GameStorage.Slot.allCases, id: \.self) { slot in
                    if storage.blocked.contains(slot) {
                        Button("Export \(slot.rawValue)…") { recover(slot) }
                    }
                }
            }.padding(6)
        }
    }

    private func useRecovery() {
        let alert = NSAlert()
        alert.messageText = "Restore the library from the recovery file?"
        alert.informativeText = "This file may contain an interrupted save. If a current library exists you must export it before replacing it. Reopen the app after restoring."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Restore")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            var backup: URL?
            if storage.contains(.currentLibrary) {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Before-recovery-\(UUID().uuidString).json"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try storage.export(.currentLibrary, to: url)
                backup = url
            }
            try storage.recoverLibrary(afterExportTo: backup)
        } catch {
            NSAlert(error: error).runModal()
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
            if slot == .recovery {
                alert.informativeText = "This recovery file differs from the library. Reset removes the recovery file and keeps the library in preferences. Keep the export to restore it later. Relaunch after resetting."
            }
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
