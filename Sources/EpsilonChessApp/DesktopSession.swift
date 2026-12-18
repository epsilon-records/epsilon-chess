import Foundation

#if os(macOS)
import AppKit
import Darwin

/// Acquire before either UI framework starts or initializes settings. Never
/// unlink the lock file. The kernel releases the lock even after SIGKILL.
@MainActor
enum DesktopSession {
    static func acquire(at file: URL) throws -> Int32 {
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return fd
    }

    private static let writer: Int32 = {
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("com.epsilonrecords.chess", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return try acquire(at: directory.appendingPathComponent("session.lock"))
        } catch {
            if (error as? POSIXError)?.code == .EAGAIN {
                // A modal alert here can leave an unattended second launch
                // hanging. Bring the current owner forward and exit promptly.
                for id in ["com.epsilonrecords.chess", "com.epsilonrecords.chess.rune-preview"] {
                    for app in NSRunningApplication.runningApplications(withBundleIdentifier: id)
                        where app.processIdentifier != getpid() {
                        app.activate(options: [])
                    }
                }
                fputs("Quit the active Epsilon Chess client before switching.\n", stderr)
                exit(EX_TEMPFAIL)
            }
            fputs("Could not lock the Epsilon Chess session: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }()

    static func start() {
        _ = writer
    }
}
#endif
