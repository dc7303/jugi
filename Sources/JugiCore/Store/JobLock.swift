import Foundation
import os

/// The advisory write lock a run holds on `runs/<job-id>/.lock` for its whole life.
///
/// It is an `fcntl` record lock, so it belongs to the process: a child process does not inherit it,
/// and the kernel frees it when the process dies, however it dies. A reader asks the kernel who
/// holds it and never takes it.
public struct JobLock: Sendable {
    public let url: URL
    /// The jugi home that `url` lies below. The lock file and its folders are opened and created from there down,
    /// without following a symbolic link below it, so taking the lock creates nothing behind a link.
    public let home: URL

    public init(url: URL, home: URL) {
        self.url = url
        self.home = home
    }

    /// Returns nil when another run holds the lock. The lock file's folder must exist, unless `creatingFolders`
    /// creates it and the folders above it. A returned lock is on the file that `url` names, so readers in every
    /// process see it. A link at the lock file or in place of a folder on the way throws `LinkInTheWay`.
    public func tryAcquire(creatingFolders: Bool = false) throws -> HeldJobLock? {
        try tryAcquire(creatingFolders: creatingFolders, afterOpening: {})
    }

    /// `afterOpening` runs between opening the lock file and locking it, while this process's table
    /// of held locks is locked, so it must not call `JobLock` or `HeldJobLock`.
    func tryAcquire(creatingFolders: Bool = false, afterOpening: @Sendable () -> Void) throws -> HeldJobLock? {
        try heldByThisProcess.withLock { held in
            let path = url.path
            for _ in 1...Self.attempts {
                if let file = try FileIdentity(path: path), held[file] != nil { return nil }
                let descriptor = try openLockFile(creatingFolders: creatingFolders)
                afterOpening()
                var request = Self.wholeFileWriteLock()
                var info = stat()
                guard fcntl(descriptor, F_SETLK, &request) == 0, fstat(descriptor, &info) == 0 else {
                    let code = errno
                    close(descriptor)
                    if code == EAGAIN || code == EACCES { return nil }
                    throw Files.failure(path, code)
                }
                let file = FileIdentity(info)
                // jugi rm deletes the lock file while it holds the lock. A descriptor opened before that
                // locks a file that readers, who go by the path, can no longer find.
                let named: FileIdentity?
                do { named = try FileIdentity(path: path) } catch { close(descriptor); throw error }
                guard named == file else {
                    close(descriptor)
                    continue
                }
                let lock = HeldJobLock(file: file, descriptor: descriptor)
                held[file] = ObjectIdentifier(lock)
                return lock
            }
            throw JugiError.fileSystem(path: path, problem: "It was deleted or replaced each time jugi locked it. Stop whatever deletes it, then try again.")
        }
    }

    private static let attempts = 3

    /// Opens the lock file to read and write, and creates it when it is missing, in its folder opened from the home
    /// down. O_NOFOLLOW makes a link at the lock file fail with ELOOP instead of creating what the link leads to.
    private func openLockFile(creatingFolders: Bool) throws -> Int32 {
        let path = url.path
        guard let folder = try Files.openFolder(url.deletingLastPathComponent(), below: home, creating: creatingFolders) else {
            throw Files.failure(path, ENOENT)
        }
        defer { close(folder) }
        let descriptor = openat(folder, url.lastPathComponent, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            let code = errno
            if code == ELOOP || Files.isLink(url.lastPathComponent, in: folder) { throw LinkInTheWay(path: path) }
            throw Files.failure(path, code)
        }
        return descriptor
    }

    public func isHeld() throws -> Bool {
        try holder() != nil
    }

    /// The process that holds the lock, or nil when none does. It is this process when this process holds it.
    func holder() throws -> pid_t? {
        try heldByThisProcess.withLock { held in
            let path = url.path
            guard let file = try FileIdentity(path: path) else { return nil }
            if held[file] != nil { return getpid() }
            let descriptor = open(path, O_RDONLY | O_CLOEXEC)
            guard descriptor >= 0 else {
                if errno == ENOENT { return nil }
                throw Files.failure(path)
            }
            defer { close(descriptor) }
            var request = Self.wholeFileWriteLock()
            guard fcntl(descriptor, F_GETLK, &request) == 0 else { throw Files.failure(path) }
            return request.l_type == F_UNLCK ? nil : request.l_pid
        }
    }

    private static func wholeFileWriteLock() -> flock {
        var request = flock()
        request.l_type = Int16(F_WRLCK)
        request.l_whence = Int16(SEEK_SET)
        return request
    }
}

/// Call `release()` after the run's last write. Without a later use, Swift may end the holder's
/// lifetime, and with it the lock, right after the last line that mentions it.
public final class HeldJobLock: Sendable {
    private let file: FileIdentity
    private let descriptor: Int32

    fileprivate init(file: FileIdentity, descriptor: Int32) {
        self.file = file
        self.descriptor = descriptor
    }

    public func release() {
        heldByThisProcess.withLock { held in
            guard held[file] == ObjectIdentifier(self) else { return }
            held[file] = nil
            close(descriptor)
        }
    }

    deinit {
        release()
    }
}

/// A file, however its path is spelled.
private struct FileIdentity: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }

    /// nil when nothing is at `path`. A symbolic link at `path` is the link itself, so a lock file that a link took
    /// the place of is not the file that was locked. Never opens the file.
    init?(path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw Files.failure(path)
        }
        self.init(info)
    }
}

// Closing any descriptor of a file drops every fcntl lock this process holds on it. So while this
// process holds a lock, it must not open and close that file again under any spelling of its path,
// and it must not take it twice.
private let heldByThisProcess = OSAllocatedUnfairLock(initialState: [FileIdentity: ObjectIdentifier]())
