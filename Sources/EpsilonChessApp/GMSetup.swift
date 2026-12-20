#if os(macOS)
import Foundation
import Observation

enum GMTier: Int, CaseIterable, Sendable {
    case small = 4, medium = 9, large = 27

    static func select(bytes: UInt64, supported: Bool) -> Self? {
        guard supported else { return nil }
        switch bytes >> 30 {
        case 32...: return .large
        case 16...: return .medium
        case 8...: return .small
        default: return nil
        }
    }

    static var device: Self? {
        #if arch(arm64) || arch(x86_64)
        if #available(macOS 14, *) {
            return select(bytes: ProcessInfo.processInfo.physicalMemory, supported: true)
        }
        #endif
        return nil
    }

    var name: String { "qwen3.5:\(rawValue)b" }
    var local: String { name + ":local" }
    var title: String { "Qwen 3.5 · \(rawValue)B" }
    var downloadGB: Int { self == .small ? 4 : self == .medium ? 8 : 20 }
    var diskGB: Int { downloadGB + 4 }
    var diskBytes: Int64 { Int64(diskGB) * 1_000_000_000 }

    // Fail closed on warning, critical or unavailable system pressure readings.
    static var normalPressure: Bool {
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 && level == 1
    }
}

enum GMSetupError: String, Error {
    case memory = "Memory is under pressure. Close other apps and try again."
    case disk = "There isn’t enough free space. Free up disk space and try again."
    case verification = "Ollama couldn’t be verified. No unverified software was started."
    case server = "Ollama couldn’t start. Check your installation and try again."
    case conflict = "The existing model is incompatible. Epsilon won’t replace it."
    case pull = "Model download or verification failed. Check your connection and free space."
    case offline = "Couldn’t connect. Check your connection and try again."
}

struct GMProgress: Equatable, Sendable {
    let label: String
    var fraction: Double?
}

typealias GMReport = @MainActor @Sendable (GMProgress) -> Void

/// Setup never receives a question, a position, or a chat transcript.
struct GMSetupService {
    enum Availability { case stopped, missing, ready }
    var memoryOK: () -> Bool = { GMTier.normalPressure }
    var freeBytes: () throws -> Int64 = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return try home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage ?? 0
    }
    var inspect: (GMTier) async throws -> Availability = { try await GMOllama.availability($0) }
    var installed: () -> URL? = { GMInstaller.existing() }
    var install: (@escaping GMReport) async throws -> URL = { try await GMInstaller.install(report: $0) }
    var start: (URL) async throws -> Void = { try await GMInstaller.start($0) }
    var pull: (GMTier, @escaping GMReport) async throws -> Void = { try await GMOllama.pull($0, report: $1) }

    func run(_ tier: GMTier, allowDownloads: Bool = true, report: @escaping GMReport) async throws {
        func check(required: Int64 = 0) throws {
            try Task.checkCancellation()
            guard memoryOK() else { throw GMSetupError.memory }
            if required > 0, ((try? freeBytes()) ?? 0) < required { throw GMSetupError.disk }
        }
        try check()
        var state = try await inspect(tier)
        var installedNow = false
        try check()
        if state == .stopped {
            let app: URL
            if let existing = installed() {
                app = existing
            } else {
                guard allowDownloads else { throw GMSetupError.server }
                try check(required: tier.diskBytes)
                app = try await install(report)
                installedNow = true
            }
            try check()
            await report(GMProgress(label: "Verifying and starting Ollama…"))
            try Task.checkCancellation()
            try await start(app)
            for _ in 0..<40 {
                try check()
                state = try await inspect(tier)
                if state != .stopped { break }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        try check()
        guard state != .stopped else { throw GMSetupError.server }
        if state == .missing {
            guard allowDownloads else { throw GMSetupError.server }
            // The initial allowance includes 2 GB for the archive and expanded application.
            try check(required: tier.diskBytes - (installedNow ? 2_000_000_000 : 0))
            try await pull(tier, report)
            try check()
            guard try await inspect(tier) == .ready else { throw GMSetupError.pull }
        }
        try check()
    }
}

@MainActor @Observable
final class GMSetup {
    enum Phase: Equatable {
        case idle, consent, working(GMProgress), failed(String), ready
    }

    private(set) var tier = GMTier.device
    private var liveService: GMSetupService? = GMSetupService()
    private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?
    private var generation = UUID()
    var active: Bool { task != nil }
    var permitsLiveDiscovery: Bool { tier != nil && liveService != nil }

    // Fixtures may simulate hardware only with an explicitly supplied service.
    // The accessibility fixture exercises consent without any service at all.
    func configureFixture(tier: GMTier?) {
        cancel()
        liveService = nil
        self.tier = tier
    }

    func review() {
        guard !active, tier != nil else { return }
        phase = .consent
    }

    func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
        phase = .idle
    }

    func approve(_ model: GameModel, service: GMSetupService? = nil) {
        guard model.permitsGM, model.gm.setup === self, !model.gm.engineOnly,
              phase == .consent, let tier, let service = service ?? liveService else { return }
        let id = UUID()
        generation = id
        phase = .working(GMProgress(label: "Checking this Mac…"))
        task = Task { [weak self, weak model] in
            do {
                try await service.run(tier) { [weak self] update in
                    guard let self, self.generation == id, self.active else { return }
                    self.phase = .working(update)
                }
                try Task.checkCancellation()
                guard let self, self.generation == id, model?.permitsGM == true else { return }
                model?.gm.rememberSetup()
                self.phase = .ready
                self.task = nil
            } catch {
                guard let self, self.generation == id else { return }
                self.phase = .failed(((error as? GMSetupError) ?? .offline).rawValue)
                self.task = nil
            }
        }
    }
}
#endif
