#if os(macOS)
import AppKit
import Darwin

/// Both packages share a defaults domain. Acquire before constructing GameModel
/// so a second launch cannot replay or overwrite a live game.
@MainActor
enum DesktopSession {
    private static let writer: Int32 = {
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("com.epsilonrecords.chess", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("session.lock")
            let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw POSIXError(.EACCES) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                throw POSIXError(.EAGAIN)
            }
            return fd
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not open the shared Epsilon Chess session"
            alert.informativeText = "Quit the other copy before switching clients. " + error.localizedDescription
            alert.runModal()
            exit(EXIT_FAILURE)
        }
    }()

    static func openGame() -> GameModel {
        _ = writer // The OS releases this descriptor on process exit.
        return GameModel(competitive: false)
    }
}
#endif
