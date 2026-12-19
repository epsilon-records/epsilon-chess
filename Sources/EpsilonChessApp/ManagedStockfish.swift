#if os(macOS)
import CryptoKit
import Darwin
import Foundation

/// Only the pinned executable in the managed installation can be uninstalled.
struct ManagedStockfish: Sendable {
    let directory: URL
    let hash: String
    private let name = "stockfish-19"
    var file: URL { directory.appending(path: name, directoryHint: .notDirectory) }

    private var unsafeFile: EngineCheckError {
        EngineCheckError(message: "The Stockfish location contains an unrecognized file or link. It was left untouched.")
    }

    /// Check the exact file descriptor, then confirm the directory entry still
    /// identifies it. Never follow a final link or recurse into a directory.
    private func verified(remove: Bool) throws {
        // Open both app-controlled directories without following links.
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let base = open(directory.deletingLastPathComponent().path, flags)
        guard base >= 0 else { throw unsafeFile }
        defer { close(base) }
        let parent = openat(base, directory.lastPathComponent, flags)
        guard parent >= 0 else { throw unsafeFile }
        defer { close(parent) }
        var entry = stat()
        guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              entry.st_mode & S_IFMT == S_IFREG, entry.st_uid == geteuid(), entry.st_nlink == 1
        else { throw unsafeFile }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw unsafeFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == entry.st_dev, opened.st_ino == entry.st_ino else {
            throw unsafeFile
        }
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { digest.update(data: chunk) }
        guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == hash else {
            throw EngineCheckError(message: "Stockfish checksum mismatch. The file will not be run or removed.")
        }
        guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              entry.st_dev == opened.st_dev, entry.st_ino == opened.st_ino,
              entry.st_nlink == 1, entry.st_uid == geteuid() else { throw unsafeFile }
        if remove && unlinkat(parent, name, 0) != 0 { throw unsafeFile }
    }

    func uninstall() throws { try verified(remove: true) }

    func checkManaged(_ selected: URL) throws {
        // Compare file identities too, covering aliases and case-insensitive paths.
        var candidate = stat(), managed = stat()
        if selected.standardizedFileURL.path == file.standardizedFileURL.path ||
            (stat(selected.path, &candidate) == 0 && stat(file.path, &managed) == 0 &&
             candidate.st_dev == managed.st_dev && candidate.st_ino == managed.st_ino) {
            try verified(remove: false)
        }
    }

    enum State: Equatable { case checking, missing, installed, blocked(String) }

    func state() -> State {
        var entry = stat()
        if lstat(file.path, &entry) != 0 && errno == ENOENT { return .missing }
        do {
            try verified(remove: false)
            return .installed
        } catch { return .blocked(error.localizedDescription) }
    }
}
#endif
