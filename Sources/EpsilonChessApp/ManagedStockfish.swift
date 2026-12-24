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
        EngineCheckError(
            message: "The Stockfish location contains an unrecognized file or link. It was left untouched.")
    }

    /// The caller owns the returned descriptor. Only the two app-controlled
    /// components below Application Support may be created here.
    private func openDirectory(create: Bool) throws -> Int32? {
        let app = directory.deletingLastPathComponent()
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let support = open(app.deletingLastPathComponent().path, flags)
        guard support >= 0 else { throw unsafeFile }
        defer { close(support) }

        func child(_ parent: Int32, _ component: String) throws -> Int32? {
            guard !["", ".", "..", "/"].contains(component) else { throw unsafeFile }
            if create && mkdirat(parent, component, 0o700) != 0 && errno != EEXIST { throw unsafeFile }
            let fd = openat(parent, component, flags)
            if fd < 0 && !create && errno == ENOENT { return nil }
            var info = stat()
            guard fd >= 0 else { throw unsafeFile }
            guard fstat(fd, &info) == 0, info.st_uid == geteuid() else {
                close(fd)
                throw unsafeFile
            }
            return fd
        }

        guard let base = try child(support, app.lastPathComponent) else { return nil }
        defer { close(base) }
        return try child(base, directory.lastPathComponent)
    }

    private func verifyBytes(_ handle: FileHandle) throws {
        try handle.seek(toOffset: 0)
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { digest.update(data: chunk) }
        guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == hash else {
            throw EngineCheckError(message: "Stockfish checksum mismatch. The file will not be run or removed.")
        }
    }

    /// Keep extraction, verification, cleanup and exclusive publication relative
    /// to the same open directory even if the visible path changes underneath us.
    func install(_ extract: (FileHandle) throws -> Void) throws {
        guard let parent = try openDirectory(create: true) else { throw unsafeFile }
        defer { close(parent) }
        var entry = stat()
        guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else { throw unsafeFile }
        let staging = ".stockfish-" + UUID().uuidString
        let fd = openat(parent, staging, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw unsafeFile }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer {
            var staged = stat()
            if !published, fstat(fd, &staged) == 0,
                fstatat(parent, staging, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                entry.st_dev == staged.st_dev, entry.st_ino == staged.st_ino
            {
                _ = unlinkat(parent, staging, 0)
            }
            try? handle.close()
        }
        try extract(handle)
        try Task.checkCancellation()
        try verifyBytes(handle)
        guard let current = try openDirectory(create: false) else { throw unsafeFile }
        defer { close(current) }
        var original = stat(), visible = stat(), opened = stat()
        guard fstat(parent, &original) == 0, fstat(current, &visible) == 0,
            original.st_dev == visible.st_dev, original.st_ino == visible.st_ino,
            fstat(fd, &opened) == 0, opened.st_nlink == 1, opened.st_uid == geteuid(),
            fstatat(parent, staging, &entry, AT_SYMLINK_NOFOLLOW) == 0,
            entry.st_dev == opened.st_dev, entry.st_ino == opened.st_ino
        else { throw unsafeFile }
        try Task.checkCancellation()
        if fremovexattr(fd, "com.apple.quarantine", 0) != 0 && errno != ENOATTR {
            throw EngineCheckError(message: "Could not prepare the verified Stockfish executable.")
        }
        guard fchmod(fd, 0o700) == 0,
            renameatx_np(parent, staging, parent, name, UInt32(RENAME_EXCL)) == 0
        else { throw unsafeFile }
        published = true
    }

    /// Check the descriptor and confirm the entry still identifies it before removal.
    private func verified(remove: Bool) throws {
        guard let parent = try openDirectory(create: false) else { throw unsafeFile }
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
        try verifyBytes(handle)
        guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
            entry.st_dev == opened.st_dev, entry.st_ino == opened.st_ino,
            entry.st_nlink == 1, entry.st_uid == geteuid()
        else { throw unsafeFile }
        if remove && unlinkat(parent, name, 0) != 0 { throw unsafeFile }
    }

    func uninstall() throws { try verified(remove: true) }

    func checkManaged(_ selected: URL) throws {
        // Compare file identities too, covering aliases and case-insensitive paths.
        var candidate = stat(), managed = stat()
        if selected.standardizedFileURL.path == file.standardizedFileURL.path
            || (stat(selected.path, &candidate) == 0 && stat(file.path, &managed) == 0
                && candidate.st_dev == managed.st_dev && candidate.st_ino == managed.st_ino)
        {
            try verified(remove: false)
        }
    }

    enum State: Equatable { case checking, missing, installed, blocked(String) }

    func state() -> State {
        do {
            guard let parent = try openDirectory(create: false) else { return .missing }
            defer { close(parent) }
            var entry = stat()
            if fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT { return .missing }
            try verified(remove: false)
            return .installed
        } catch { return .blocked(error.localizedDescription) }
    }
}
#endif
