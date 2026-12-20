#if os(macOS)
import AppKit
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

@MainActor
final class EngineSelectionTests: XCTestCase {
    private var folder: URL!
    private var savedPath = ""
    private var savedMatch: Any?

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        savedPath = AppSettings.shared.externalEnginePath
        savedMatch = UserDefaults.standard.object(forKey: "engineMatchSettings.v1")
    }

    override func tearDown() async throws {
        AppSettings.shared.externalEnginePath = savedPath
        UserDefaults.standard.set(savedMatch, forKey: "engineMatchSettings.v1")
        UserDefaults.standard.removePersistentDomain(forName: folder.lastPathComponent)
        try? FileManager.default.removeItem(at: folder)
    }

    private func engine(_ name: String, _ body: String, mode: Int = 0o700) throws -> String {
        let file = folder.appendingPathComponent(name)
        try "#!/bin/sh\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        return file.path
    }

    private func uciEngine(_ name: String = "engine") throws -> String {
        try engine(name, "while read -r l; do case \"$l\" in uci) echo id name Test Fish 1; echo uciok ;; quit) exit ;; esac; done")
    }

    private func model(saved: EngineMatchSettings) throws -> GameModel {
        UserDefaults.standard.set(try JSONEncoder().encode(saved), forKey: "engineMatchSettings.v1")
        return GameModel(competitive: false, defaults: UserDefaults(suiteName: folder.lastPathComponent)!)
    }

    /// The reported bug: an engine chosen in Settings, yet the match said to select one.
    func testEngineChosenInSettingsIsUsedByTheMatch() throws {
        AppSettings.shared.externalEnginePath = ""
        let model = try model(saved: .defaults())
        // Chosen after launch, as in the report.
        let path = try uciEngine()
        AppSettings.shared.externalEnginePath = path
        for side in [\EngineMatchSettings.firstEngine, \.secondEngine] {
            var draft = model.engineMatchDraft
            draft[keyPath: side].choice = .external
            XCTAssertEqual(draft[keyPath: side].executablePath, path)
            XCTAssertTrue(model.startEngineMatch(draft), model.engineMatchError ?? "")
            model.stopEngineMatch()
        }
        model.newLocalGame()
    }

    func testMatchKeepsItsOwnWorkingEngineAndReplacesAMissingOne() throws {
        let own = try uciEngine("own"), chosen = try uciEngine("chosen")
        AppSettings.shared.externalEnginePath = chosen
        var saved = EngineMatchSettings.defaults()
        saved.firstEngine = EngineMatchSide(choice: .external, executablePath: own, reportedName: "Own")
        saved.secondEngine = EngineMatchSide(choice: .external, executablePath: folder.path + "/gone", reportedName: "Gone")
        saved.firstEngineStartsWhite = false
        let draft = try model(saved: saved).engineMatchDraft
        // White comes first.
        XCTAssertEqual(draft.firstEngine, EngineMatchSide(choice: .external, executablePath: chosen))
        XCTAssertEqual(draft.secondEngine, saved.firstEngine)
        XCTAssertTrue(draft.firstEngineStartsWhite)
    }

    func testCatalogueRequiresSuccessfulProbeForCurrentFile() async throws {
        let good = try uciEngine()
        let bad = try engine("not-uci", "exit 1")
        let probe = EngineProbe()
        XCTAssertFalse(probe.canAssign(good))
        await probe.check(good)
        XCTAssertTrue(probe.canAssign(good))
        XCTAssertFalse(probe.canAssign(bad))
        await probe.check(bad)
        XCTAssertFalse(probe.canAssign(bad))
        XCTAssertFalse(probe.canAssign(good))
        await probe.check("")
        XCTAssertFalse(probe.canAssign(""))
    }

    func testCatalogueSelectionChangesOneSideAndClearsOldName() {
        var draft = EngineMatchSettings.defaults()
        draft.secondEngine.reportedName = "Old"
        draft.secondEngine.selectExternal("/new")
        XCTAssertEqual(draft.secondEngine, EngineMatchSide(choice: .external, executablePath: "/new"))
        XCTAssertEqual(draft.firstEngine, EngineMatchSettings.defaults().firstEngine)
    }

    func testMatchErrorNamesTheProblem() throws {
        AppSettings.shared.externalEnginePath = ""
        let model = try model(saved: .defaults())
        for (path, expected) in [("", "No engine chosen"), (folder.path + "/gone", "no longer"),
                                 (folder.path, "folder"), (try engine("plain", "", mode: 0o600), "not a program")] {
            var draft = model.engineMatchDraft
            draft.secondEngine = EngineMatchSide(choice: .external, executablePath: path)
            XCTAssertFalse(model.startEngineMatch(draft))
            XCTAssertTrue(model.engineMatchError?.contains(expected) == true, model.engineMatchError ?? "nil")
        }
    }

    func testHandshakeReportsNameOrReason() async throws {
        let name = try await EngineCheck.name(path: try uciEngine())
        XCTAssertEqual(name, "Test Fish 1")
        for (path, expected) in [
            (try engine("silent", "while read -r l; do :; done"), "did not answer"),
            (try engine("quits", "exit 3"), "closed without answering"),
            (try engine("killed", "kill -9 $$"), "macOS stopped"),
            (folder.path + "/gone", "no longer"),
        ] {
            do {
                _ = try await EngineCheck.name(path: path, timeout: 1)
                XCTFail("Accepted \(path)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(expected), error.localizedDescription)
            }
        }
    }

    func testCancelledHandshakeStopsTheEngine() async throws {
        let path = try engine("slow", "echo $$ > \"$0.pid\"; while read -r l; do :; done")
        let check = Task { try await EngineCheck.name(path: path, timeout: 30) }
        var pid: pid_t = 0
        for _ in 0..<100 where pid == 0 {
            try await Task.sleep(for: .milliseconds(20))
            pid = pid_t((try? String(contentsOfFile: path + ".pid", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
        }
        XCTAssertGreaterThan(pid, 0)
        guard pid > 0 else { check.cancel(); return }
        check.cancel()
        do {
            _ = try await check.value
            XCTFail("A cancelled check returned a name")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(kill(pid, 0), -1)
    }

    /// Samples for review, in both appearances. The layout itself is not asserted.
    func testRenderMatchSheet() async throws {
        AppSettings.shared.externalEnginePath = ""
        var saved = EngineMatchSettings.defaults()
        saved.firstEngine = EngineMatchSide(choice: .external, executablePath: try uciEngine("test-fish"))
        saved.secondEngine = EngineMatchSide(choice: .external, executablePath: folder.path + "/gone")
        let model = try model(saved: saved)
        for scheme in [ColorScheme.light, .dark] {
            let host = BoardHost(EngineMatchView(model: model).environment(\.colorScheme, scheme)
                .background(Color(nsColor: .windowBackgroundColor)), size: CGSize(width: 560, height: 640))
            host.window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            defer { host.close() }
            for _ in 0..<4 { try await host.settle() }
            let image = try host.image()
            guard let path = ProcessInfo.processInfo.environment["BOARD_RENDER_DIR"] else { continue }
            let dir = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            try data.write(to: dir.appendingPathComponent("match-sheet-\(scheme == .dark ? "dark" : "light").png"))
        }
    }
}
#endif
