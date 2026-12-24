#if os(macOS)
import AppKit
import Foundation
import SwiftUI

struct EngineCatalogEntry: Identifiable {
    let id: String
    let name: String
    let detail: String
    let releasesURL: URL
    let repository: String

    static let entries: [Self] = [
        .init(
            id: "stockfish", name: "Stockfish", detail: "Powerful open-source classical chess engine · GPL-3.0",
            releasesURL: URL(string: "https://github.com/official-stockfish/Stockfish/releases")!,
            repository: "official-stockfish/Stockfish"),
        .init(
            id: "lc0", name: "Leela Chess Zero", detail: "Neural-network chess engine · GPL-3.0",
            releasesURL: URL(string: "https://github.com/LeelaChessZero/lc0/releases")!,
            repository: "LeelaChessZero/lc0"),
        .init(
            id: "fairy", name: "Fairy-Stockfish", detail: "UCI engine for chess and variants · GPL-3.0",
            releasesURL: URL(string: "https://github.com/fairy-stockfish/Fairy-Stockfish/releases")!,
            repository: "fairy-stockfish/Fairy-Stockfish"),
    ]
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
    }
    let assets: [Asset]
}

@MainActor
@Observable
final class EngineGalleryModel {
    private(set) var downloading: String?
    private(set) var status = ""
    private(set) var installed: [String: String] = [:]
    private let defaults = UserDefaults.standard

    init() {
        for entry in EngineCatalogEntry.entries {
            if let path = defaults.string(forKey: "engineGallery.\(entry.id)"),
                FileManager.default.isExecutableFile(atPath: path)
            {
                installed[entry.id] = path
            }
        }
    }

    /// Register an explicitly selected local executable. Registration does not execute it.
    func register(_ entry: EngineCatalogEntry, url: URL) {
        guard url.isFileURL, FileManager.default.isExecutableFile(atPath: url.path),
            (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else {
            status = "Select a regular executable file."
            return
        }
        installed[entry.id] = url.path
        defaults.set(url.path, forKey: "engineGallery.\(entry.id)")
        status = "Registered \(entry.name). Only launch engines you trust."
    }

    /// Remove registration without deleting a user-owned executable.
    func unregister(_ entry: EngineCatalogEntry) {
        installed.removeValue(forKey: entry.id)
        defaults.removeObject(forKey: "engineGallery.\(entry.id)")
        status = "Removed \(entry.name) registration. The executable was not deleted."
    }

    /// Download the upstream release archive into the user's Downloads directory.
    /// No downloaded code is executed automatically.
    func download(_ entry: EngineCatalogEntry) {
        guard downloading == nil else { return }
        downloading = entry.id
        status = "Looking up the latest \(entry.name) release…"
        Task {
            defer { downloading = nil }
            do {
                var request = URLRequest(
                    url: URL(string: "https://api.github.com/repos/\(entry.repository)/releases/latest")!)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.timeoutInterval = 30
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw NSError(
                        domain: "EngineGallery", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Cannot fetch the latest GitHub release."])
                }
                let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
                let arch = ProcessInfo.processInfo.machineHardwareName
                let candidates = release.assets.filter {
                    let name = $0.name.lowercased()
                    let mac = name.contains("mac") || name.contains("osx") || name.contains("darwin")
                    let universal = name.contains("universal")
                    let architecture =
                        universal
                        || (arch == "arm64"
                            ? (name.contains("arm64") || name.contains("apple-silicon") || name.contains("m1"))
                            : (name.contains("x64") || name.contains("x86-64") || name.contains("x86_64")))
                    return mac && architecture && (name.hasSuffix(".zip") || name.hasSuffix(".tar.gz"))
                }
                guard let asset = candidates.first else {
                    throw NSError(
                        domain: "EngineGallery", code: 2,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "No compatible macOS release archive found. Use the official releases page."
                        ])
                }
                status = "Downloading \(asset.name)…"
                let (temporary, downloadResponse) = try await URLSession.shared.download(
                    from: asset.browser_download_url)
                guard (downloadResponse as? HTTPURLResponse)?.statusCode == 200 else {
                    throw NSError(
                        domain: "EngineGallery", code: 3, userInfo: [NSLocalizedDescriptionKey: "Download failed."])
                }
                let destination = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent(asset.name)
                if FileManager.default.fileExists(atPath: destination.path) {
                    throw NSError(
                        domain: "EngineGallery", code: 4,
                        userInfo: [
                            NSLocalizedDescriptionKey:
                                "A file with this name already exists in Downloads. Move it before downloading again."
                        ])
                }
                try FileManager.default.moveItem(at: temporary, to: destination)
                status =
                    "Downloaded \(asset.name) to Downloads. Extract the archive and select the executable in Engine Matches."
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                status = "\(entry.name): \(error.localizedDescription)"
            }
        }
    }
}

private extension ProcessInfo {
    var machineHardwareName: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }
}

struct EngineGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var gallery = EngineGalleryModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Engine Gallery").font(.title2.weight(.semibold))
            Text(
                "Browse open-source UCI chess engines. Download official release archives, then choose their executable in Engine Matches."
            )
            .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(EngineCatalogEntry.entries) { entry in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(entry.name).font(.headline)
                            Text(entry.detail).font(.subheadline).foregroundStyle(.secondary)
                            if let path = gallery.installed[entry.id] {
                                Text("Registered: " + path).font(.caption).foregroundStyle(.secondary).textSelection(
                                    .enabled)
                            }
                            HStack {
                                Button {
                                    gallery.download(entry)
                                } label: {
                                    Label(
                                        gallery.downloading == entry.id ? "Downloading…" : "Download",
                                        systemImage: "arrow.down.circle")
                                }
                                .disabled(gallery.downloading != nil)
                                Button("Register executable…") {
                                    let panel = NSOpenPanel()
                                    panel.canChooseDirectories = false
                                    panel.canChooseFiles = true
                                    panel.allowsMultipleSelection = false
                                    if panel.runModal() == .OK, let url = panel.url {
                                        gallery.register(entry, url: url)
                                    }
                                }
                                if gallery.installed[entry.id] != nil {
                                    Button("Remove registration") { gallery.unregister(entry) }
                                }
                                Button("Official releases") {
                                    NSWorkspace.shared.open(entry.releasesURL)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                    }
                }
            }
            if gallery.downloading != nil { ProgressView() }
            Text(gallery.status)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 660, minHeight: 470)
    }
}
#endif
