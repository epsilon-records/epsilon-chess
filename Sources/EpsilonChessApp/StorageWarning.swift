#if os(macOS)
import SwiftUI
import AppKit

struct StorageWarning: View {
    let model: GameModel
    private var storage: GameStorage { model.storage }

    var body: some View {
        if let warning = storage.warning {
            VStack(alignment: .leading, spacing: 4) {
                Label(warning.message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                if let location = warning.recoveryLocation {
                    Text(location.path).font(.caption).textSelection(.enabled)
                }
                HStack {
                    if let location = warning.recoveryLocation {
                        Button("Show in Finder") {
                            // Select the closest item that exists.
                            var url = location
                            while url.path != "/", !FileManager.default.fileExists(atPath: url.path) {
                                url.deleteLastPathComponent()
                            }
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                    if warning.canContinueWithoutRecovery {
                        Button("Save Without Recovery File…") { continueWithoutRecovery() }
                    }
                    if warning.canRestoreRecovery {
                        Button("Use Recovery File…") { useRecovery() }
                    }
                    if warning.canCombine {
                        Button("Combine Libraries…") { combine() }
                    }
                    ForEach(warning.exports, id: \.self) { slot in
                        Button("Export \(slot.rawValue)…") { recover(slot) }
                    }
                }
            }.padding(6)
        }
    }

    private func confirm(_ title: String, _ details: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func exportLibrary(named name: String) throws -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name)-\(UUID().uuidString).json"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try storage.export(.currentLibrary, to: url)
        return url
    }

    private func continueWithoutRecovery() {
        guard
            confirm(
                "Save without the recovery file?",
                "Games are saved in preferences only, until you reopen the app. The item at the recovery location is not changed. Fix or move it to use the recovery file again.",
                action: "Save Without It")
        else { return }
        model.continueWithoutRecovery()
    }

    private func combine() {
        guard
            confirm(
                "Combine both libraries?",
                "An older app version changed its own library. First export the current library. Then every game from both is kept, including games you deleted from only one of them. The older library itself is not changed. Reopen the app afterwards.",
                action: "Export and Combine")
        else { return }
        do {
            guard let url = try exportLibrary(named: "Before-combining") else { return }
            try storage.combineLibraries(afterExportTo: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func useRecovery() {
        guard
            confirm(
                "Restore the library from the recovery file?",
                "The recovery file replaces the current library. It is newer if a save was interrupted, and older if you saved without it.\n\n"
                    + (storage.recoveryComparison.map { $0 + "\n\n" } ?? "")
                    + "If a current library exists you must export it first. Restore Library can add its games again later. Reopen the app after restoring.",
                action: "Restore")
        else { return }
        do {
            var backup: URL?
            if storage.isStored(.currentLibrary) {
                guard let url = try exportLibrary(named: "Before-recovery") else { return }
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
            alert.informativeText = storage.resetEffect(slot)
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
