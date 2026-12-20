#if os(macOS)
import AppKit
import ChessCore
import SwiftUI
import XCTest
@testable import EpsilonChessApp

final class GMSetupTests: XCTestCase {
    func testPhysicalMemoryTiers() {
        let gib: UInt64 = 1 << 30
        for (bytes, tier) in [(8 * gib - 1, nil as GMTier?), (8 * gib, .small),
                              (16 * gib - 1, .small), (16 * gib, .medium),
                              (32 * gib - 1, .medium), (32 * gib, .large), (128 * gib, .large)] {
            XCTAssertEqual(GMTier.select(bytes: bytes, supported: true), tier)
            XCTAssertNil(GMTier.select(bytes: bytes, supported: false))
        }
        XCTAssertEqual(GMTier.allCases.map(\.name), ["qwen3.5:4b", "qwen3.5:9b", "qwen3.5:27b"])
        XCTAssertEqual(GMTier.allCases.map(\.diskGB), [8, 12, 24])
    }

    @MainActor func testFixedSelectionIgnoresOtherTagsAndRejectsRemoteMetadata() async throws {
        let info = #"{"details":{"family":"qwen35","parameter_size":"9.0B"},"capabilities":["completion"]}"#
        let names = ["a:latest", "qwen3.5:9b-cloud", "qwen3.5:4b", "qwen3.5:9b", "qwen3.5:27b"]
        for order in [names, Array(names.reversed())] {
            let entries = order.map { ["name": $0, "size": 6_600_000_000] as [String: Any] }
            let catalog = try JSONSerialization.data(withJSONObject: ["models": entries])
            let selected = try await GMOllama.select(.medium, in: catalog) { request in
                XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/api/show")
                let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(body, ["model": "qwen3.5:9b:local"])
                // Ollama reports the GGUF and MLX families differently.
                let family = order == names ? "qwen35" : "qwen3_5"
                return Data(info.replacingOccurrences(of: "qwen35", with: family).utf8)
            }
            XCTAssertEqual(selected?.name, "qwen3.5:9b")
        }
        for name in ["qwen3.5:9b:cloud", "../qwen3.5:9b", "qwen3.5:9b\n", "other:9b"] {
            let catalog = try JSONSerialization.data(withJSONObject: ["models": [["name": name, "size": 1]]])
            let result = try await GMOllama.select(.medium, in: catalog) { _ in XCTFail(); return Data() }
            XCTAssertNil(result)
        }
        for property in [#""remote_model":"proxy""#, #""remote_host":"https://example.org""#,
                         #""model":"other:9b""#, #""capabilities":["embedding"]"#] {
            let catalog = #"{"models":[{"name":"qwen3.5:9b","size":1,\#(property)}]}"#
            do {
                _ = try await GMOllama.select(.medium, in: Data(catalog.utf8)) { _ in XCTFail(); return Data() }
                XCTFail("Accepted conflicting metadata")
            } catch GMSetupError.conflict {}
        }
        for badInfo in [info.replacingOccurrences(of: "qwen35", with: "other"),
                        info.replacingOccurrences(of: "9.0B", with: "27B"),
                        info.replacingOccurrences(of: "completion", with: "embedding"),
                        info.replacingOccurrences(of: #""details""#, with: #""remote_host":"remote","details""#)] {
            do {
                let catalog = #"{"models":[{"name":"qwen3.5:9b","size":1}]}"#
                _ = try await GMOllama.select(.medium, in: Data(catalog.utf8)) { _ in Data(badInfo.utf8) }
                XCTFail("Accepted invalid model details")
            } catch GMSetupError.conflict {}
        }
    }

    @MainActor func testPullIsLocalAndProgressFailsClosed() throws {
        let request = try GMOllama.pullRequest(.large)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:11434/api/pull")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "qwen3.5:27b:local")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body.count, 2)
        let progress = try GMOllama.PullRecord.parse(#"{"status":"pulling abc","completed":12,"total":24}"#)
        XCTAssertEqual(progress?.fraction, 0.5)
        XCTAssertNil(try GMOllama.PullRecord.parse(#"{"status":"success"}"#))
        for line in ["{}", "truncated", #"{"error":"offline","status":"success"}"#,
                     #"{"status":"pulling","completed":25,"total":24}"#] {
            XCTAssertThrowsError(try GMOllama.PullRecord.parse(line))
        }
    }

    func testInstallationTrustBoundary() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("tampered".utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertThrowsError(try GMInstaller.verifyArchive(tmp))
        XCTAssertTrue(GMInstaller.allowedAsset(URL(string: "https://release-assets.githubusercontent.com/asset")!))
        for url in ["https://release-assets.githubusercontent.com.example.org", "http://release-assets.githubusercontent.com",
                    "https://user@release-assets.githubusercontent.com", "https://example.org"] {
            XCTAssertFalse(GMInstaller.allowedAsset(URL(string: url)!))
        }
        var commands = [[String]]()
        try GMInstaller.verify(tmp) { commands.append([$0] + $1) }
        XCTAssertEqual(commands.map { $0[0] }, ["/usr/bin/codesign", "/usr/bin/codesign", "/usr/sbin/spctl"])
        for index in 0...1 {
            let flags = commands[index].joined(separator: " ")
            XCTAssertTrue(flags.contains("3MU9H2V9Y9"))
            XCTAssertTrue(flags.contains(index == 0 ? "com.electron.ollama" : "ai.ollama.ollama"))
        }
        for failure in 0...2 {
            var count = 0
            XCTAssertThrowsError(try GMInstaller.verify(tmp) { _, _ in
                defer { count += 1 }
                if count == failure { throw GMSetupError.verification }
            })
            XCTAssertEqual(count, failure + 1)
        }
    }

    private func fixture() -> GMSetupService {
        GMSetupService(memoryOK: { true }, freeBytes: { Int64.max },
                       inspect: { _ in .ready }, installed: { nil },
                       install: { _ in XCTFail("Unexpected install"); throw GMSetupError.offline },
                       start: { _ in XCTFail("Unexpected launch") },
                       pull: { _, _ in XCTFail("Unexpected pull") })
    }

    func testExistingServerAndExistingInstallAreReused() async throws {
        var service = fixture()
        service.freeBytes = { 0 }
        try await service.run(.small) { _ in }
        var started = false
        let app = URL(fileURLWithPath: "/Applications/Ollama.app")
        service.inspect = { _ in started ? .ready : .stopped }
        service.installed = { app }
        service.start = { XCTAssertEqual($0, app); started = true }
        try await service.run(.small) { _ in }
        XCTAssertTrue(started)
    }

    func testAskNeverDownloadsAfterSetup() async throws {
        var service = fixture()
        for state in [GMSetupService.Availability.stopped, .missing] {
            service.inspect = { _ in state }
            do { try await service.run(.small, allowDownloads: false) { _ in }; XCTFail() }
            catch GMSetupError.server {}
        }
    }

    func testInstallStartPullAndRevalidate() async throws {
        var service = fixture()
        var steps = [String]()
        var states: [GMSetupService.Availability] = [.stopped, .missing, .ready]
        service.inspect = { _ in steps.append("inspect"); return states.removeFirst() }
        service.install = { _ in steps.append("install"); return URL(fileURLWithPath: "/fixture") }
        service.start = { _ in steps.append("start") }
        service.pull = { tier, _ in XCTAssertEqual(tier, .medium); steps.append("pull") }
        try await service.run(.medium) { _ in }
        XCTAssertEqual(steps, ["inspect", "install", "start", "inspect", "pull", "inspect"])
    }

    func testPressureDiskOfflineAndFailedVerificationStopSetup() async throws {
        var service = fixture()
        service.memoryOK = { false }
        do { try await service.run(.large) { _ in }; XCTFail() } catch GMSetupError.memory {}
        service.memoryOK = { true }
        service.freeBytes = { GMTier.large.diskBytes - 1 }
        for state in [GMSetupService.Availability.stopped, .missing] {
            service.inspect = { _ in state }
            do { try await service.run(.large) { _ in }; XCTFail() } catch GMSetupError.disk {}
        }
        service.freeBytes = { Int64.max }
        service.inspect = { _ in .stopped }
        service.install = { _ in throw URLError(.notConnectedToInternet) }
        do { try await service.run(.large) { _ in }; XCTFail() } catch URLError.notConnectedToInternet {}
        service.install = { _ in throw GMSetupError.verification }
        do { try await service.run(.large) { _ in }; XCTFail() } catch GMSetupError.verification {}
        service.inspect = { _ in .missing }
        service.pull = { _, _ in }
        do { try await service.run(.large) { _ in }; XCTFail() } catch GMSetupError.pull {}
    }

    @MainActor func testUnsupportedHardwareKeepsEngineEvidenceWithoutSetup() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = GameModel(competitive: false, record: GameRecord(), defaults: defaults)
        let setup = model.gm.setup
        XCTAssertEqual(setup.tier, GMTier.device)
        // Exercise the real unavailable device on small runners. Simulate it elsewhere.
        if GMTier.device != nil {
            setup.configureFixture(tier: GMTier.select(bytes: 7 << 30, supported: true))
        }
        XCTAssertFalse(setup.permitsLiveDiscovery)
        XCTAssertNil(setup.tier)
        setup.review()
        setup.approve(model, service: fixture())
        XCTAssertEqual(setup.phase, .idle)
        XCTAssertFalse(setup.active)
        model.gm.draft = "What is the plan?"
        model.gm.ask(model)
        await model.gm.running?.value
        XCTAssertEqual(model.gm.turns.last?.provider, "Epsilon")
        XCTAssertNotNil(model.gm.turns.last?.facts)
        XCTAssertFalse(defaults.bool(forKey: "gm.startOllama"))
    }

    @MainActor func testConsentRetryOptOutAndLateResult() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = GameModel(competitive: false, record: GameRecord(), defaults: defaults)
        let setup = model.gm.setup
        setup.configureFixture(tier: .medium)
        XCTAssertEqual(setup.tier, .medium)
        XCTAssertFalse(setup.permitsLiveDiscovery)
        var service = fixture()
        var attempts = 0
        service.inspect = { _ in attempts += 1; throw URLError(.notConnectedToInternet) }
        setup.approve(model, service: service)
        XCTAssertFalse(setup.active)
        setup.review()
        XCTAssertEqual(setup.phase, .consent)
        setup.approve(model) // The AX fixture has no live service, even on a supported Mac.
        XCTAssertFalse(setup.active)
        XCTAssertEqual(setup.phase, .consent)
        setup.cancel()
        XCTAssertEqual(setup.phase, .idle)
        XCTAssertEqual(attempts, 0)
        setup.review()
        setup.approve(model, service: service)
        for _ in 0..<100 where setup.active { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(setup.phase, .failed(GMSetupError.offline.rawValue))
        setup.review()
        XCTAssertEqual(attempts, 1)
        var resume: CheckedContinuation<Void, Never>?
        service.inspect = { _ in
            await withCheckedContinuation { resume = $0 }
            return .missing
        }
        setup.approve(model, service: service)
        for _ in 0..<100 where resume == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(resume)
        model.gm.engineOnly = true
        resume?.resume()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(setup.phase, .idle)
        XCTAssertFalse(setup.active)
        setup.review()
        setup.approve(model, service: fixture())
        XCTAssertFalse(setup.active)
        let restricted = GameModel(competitive: true, record: GameRecord(), defaults: defaults)
        restricted.gm.engineOnly = false
        restricted.gm.setup.configureFixture(tier: .medium)
        restricted.gm.setup.review()
        XCTAssertEqual(restricted.gm.setup.phase, .consent)
        restricted.gm.setup.approve(restricted, service: fixture())
        XCTAssertFalse(restricted.gm.setup.active)
    }

    @MainActor func testCancelDuringPullAndIgnoreLateProgress() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = GameModel(competitive: false, record: GameRecord(), defaults: defaults)
        let setup = model.gm.setup
        setup.configureFixture(tier: .medium)
        XCTAssertEqual(setup.tier, .medium)
        XCTAssertFalse(setup.permitsLiveDiscovery)
        var service = fixture()
        service.inspect = { _ in .missing }
        let cancelled = expectation(description: "Pull observed cancellation")
        let update = GMProgress(label: "Layer", fraction: 0.25)
        service.pull = { tier, report in
            XCTAssertEqual(tier, .medium)
            await report(update)
            do { try await Task.sleep(for: .seconds(5)) }
            catch {
                await report(GMProgress(label: "Late"))
                cancelled.fulfill()
                throw error
            }
        }
        setup.review()
        setup.approve(model, service: service)
        for _ in 0..<100 where setup.phase != .working(update) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(setup.phase, .working(update))
        setup.cancel()
        await fulfillment(of: [cancelled], timeout: 1)
        XCTAssertEqual(setup.phase, .idle)
        XCTAssertFalse(defaults.bool(forKey: "gm.startOllama"))
        setup.review()
        setup.approve(model, service: fixture())
        for _ in 0..<100 where setup.active { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(setup.phase, .ready)
        XCTAssertTrue(defaults.bool(forKey: "gm.startOllama"))
        model.gm.engineOnly = true
        XCTAssertFalse(defaults.bool(forKey: "gm.startOllama"))
    }

    @MainActor func testSetupPreviews() throws {
        let phases: [(String, GMSetup.Phase)] = [
            ("consent", .consent),
            ("progress", .working(GMProgress(label: "Downloading model layer…", fraction: 0.42))),
            ("offline", .failed(GMSetupError.offline.rawValue))
        ]
        for (name, phase) in phases {
            let view = GMSetupCard(tier: .medium, phase: phase, approve: {}, retry: {}, cancel: {})
                .frame(width: 300).padding(16).background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            XCTAssertEqual(size.width, 332, accuracy: 1)
            XCTAssertGreaterThan(size.height, 120)
            guard let path = ProcessInfo.processInfo.environment["GM_RENDER_DIR"] else { continue }
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent(name + ".png"))
        }
    }
}
#endif
