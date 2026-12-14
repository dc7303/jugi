import Foundation

public enum SchedulerError: Error, Equatable, CustomStringConvertible {
    case programNotExecutable(String)
    /// `scheduler on` cannot open or lock the file through which `on` and `off` of one home take turns.
    case cannotLock(path: String, problem: LockProblem)
    /// Another `scheduler on` or `off` of the home held the lock for the whole wait.
    case lockHeld(path: String, seconds: Int)

    public var description: String {
        let unchanged = "jugi scheduler on and off of one home take turns through this lock, so this command left the launchd entry as it was."
        let again = "then run jugi scheduler on again."
        switch self {
        case .programNotExecutable(let path):
            return "\(path) is not an executable file at an absolute path, so launchd could not start it. Give the jugi executable with --program."
        case .cannotLock(let path, .unusableLock(let reason, nil)):
            return "jugi cannot lock \(path), because \(reason). \(unchanged) Delete \(path), \(again)"
        case .cannotLock(let path, .unusableLock(let reason, let folder?)):
            return "jugi cannot lock \(path), because \(reason). \(unchanged) Make \(folder) a folder that you can write to, such as with \(shellCommand(["chmod", "u+rwx", folder])), delete \(path), \(again)"
        case .cannotLock(let path, .folderLink(let folder, let target, let reason)):
            return "jugi cannot lock \(path), because \(folder) is a symbolic link to \(target), which \(reason). \(unchanged) Delete the link \(folder), \(again)"
        case .cannotLock(let path, .notAFolder(let folder)):
            return "jugi cannot lock \(path), because \(folder) is not a folder. \(unchanged) Move \(folder) away, \(again)"
        case .cannotLock(let path, .unwritableFolder(let folder, let problem)):
            return "jugi cannot lock \(path): \(problem). \(unchanged) Make \(folder) a folder that you can write to, such as with \(shellCommand(["chmod", "u+rwx", folder])), \(again)"
        case .cannotLock(let path, .noLocks(let home, let problem)):
            return "jugi cannot lock \(path): \(problem). The file system that holds \(home) has no advisory locks. jugi scheduler on and off of one home take turns through this lock, and each run locks its job in the same home, so this command left the launchd entry as it was. Run jugi scheduler off, move the home to a disk that has them, such as the startup disk, set JUGI_HOME to its new path, \(again)"
        case .cannotLock(let path, .other(let problem)):
            return "jugi cannot lock \(path): \(problem). \(unchanged) Fix that problem, \(again)"
        case .lockHeld(let path, let seconds):
            return "Another jugi scheduler on or off for this home held \(path) for \(seconds) seconds, so this command left the launchd entry as it was. Run it again when that one has ended."
        }
    }
}

/// Why `scheduler on` cannot lock `scheduler/.lock`. Each case has a fix that changes nothing outside the home, except
/// jugi's own `.lock` in the folder that a `scheduler/` link leads to.
public enum LockProblem: Equatable, Sendable {
    /// Something other than a file that this user can open is at `.lock`, and deleting it lets `on` create the file.
    /// `reason` says what is there. `unwritableFolder` is `scheduler/` when the user must make it writable first.
    case unusableLock(reason: String, unwritableFolder: String?)
    /// `folder`, which is `scheduler/`, is a symbolic link to `target`, and `reason` says why jugi cannot lock there: the
    /// target is not a folder that the user can write to, or lies on a file system without advisory locks.
    case folderLink(folder: String, target: String, reason: String)
    /// `folder`, which is `scheduler/`, is not a folder.
    case notAFolder(folder: String)
    /// The user cannot create `.lock` in `folder`, which is `scheduler/`.
    case unwritableFolder(folder: String, problem: String)
    /// The file system that holds `home` has no advisory locks.
    case noLocks(home: String, problem: String)
    case other(String)
}

public struct SchedulerCheck: Equatable, Sendable {
    public let label: String
    public let file: String
    /// The health that the files give, with `notLoaded` added when launchd does not have the entry.
    public let health: SchedulerHealth
    public let launchd: LaunchdState
    /// The program in the entry file, when the file can be read.
    public let program: String?
    public let heartbeat: Date?

    public var passed: Bool {
        guard health == .ok, case .loaded(let end) = launchd else { return false }
        return end == nil || end == .exited(0)
    }

    /// Whether `jugi scheduler status` calls the scheduler off: there is no entry, and launchd has none. When the check
    /// neither passed nor is off, the scheduler is not working.
    public var isOff: Bool { health == .off && launchd == .notLoaded }
}

public struct SchedulerControl {
    public var store: Store
    public var userHome: URL
    public var launchctl: any Launchctl
    /// The time of day, for the age of the heartbeat.
    public var clock: () -> Date
    /// Time that setting the clock does not move, for the waits, so that a clock set back does not make them longer.
    public var uptime: () -> ContinuousClock.Instant = { .now }
    public var sleep: (TimeInterval) -> Void
    /// Gets the sentence, once, when this call finds the lock held and waits for another `on` or `off` of the home.
    public var onWait: (String) -> Void = { _ in }
    public var tickWait: TimeInterval = 10
    /// How long `on` or `off` waits for another `on` or `off` of the home. One holds the lock for at most about 32
    /// seconds: two calls of launchctl, each stopped after 11 seconds, and the wait for the tick.
    public var lockWait: TimeInterval = 40

    public init(store: Store, userHome: URL, launchctl: any Launchctl, clock: @escaping () -> Date, sleep: @escaping (TimeInterval) -> Void) {
        self.store = store
        self.userHome = userHome
        self.launchctl = launchctl
        self.clock = clock
        self.sleep = sleep
    }

    public var label: String { LaunchdEntry.label(home: store.home, userHome: userHome) }
    public var file: URL { LaunchdEntry.file(home: store.home, userHome: userHome) }

    public enum TurnedOn: Equatable, Sendable {
        /// `program` is the program that the entry holds, which may be written shorter than the one given.
        case ticked(Date, program: String)
        /// The entry is loaded, but no tick wrote the heartbeat within `tickWait`.
        case noTick
    }

    public func turnOn(program given: String) throws -> TurnedOn {
        let program = withoutDots(given)
        guard isExecutableFile(program) else { throw SchedulerError.programNotExecutable(program) }
        // launchd would create the missing folders of tick.log itself, with modes that let other users list them.
        try Files.makeFolders(store.schedulerFolder)
        try Files.makeFolders(file.deletingLastPathComponent())
        return try whileLocked(orWithoutTheLock: false) {
            // Unloaded before the file changes, so that a launchctl that does not answer leaves the file naming what launchd may run.
            _ = try launchctl.bootout(label)
            let entry = LaunchdEntry(home: store.home, userHome: userHome, program: program, id: UUID().uuidString)
            try Files.write(entry.propertyList, to: file)
            try launchctl.bootstrap(file)
            let deadline = uptime().advanced(by: .seconds(tickWait))
            while true {
                // Only a tick of the entry that this call loaded writes its id: not a tick of the entry before, which may
                // end after the unload, and not a tick that a person runs.
                if let beat = store.heartbeatRecord(), beat.entry == entry.id {
                    return .ticked(beat.time, program: entry.program)
                }
                guard uptime() < deadline else { return .noTick }
                // launchctl returns some 20 ms after the load, mostly before the first tick has written the heartbeat.
                sleep(0.05)
            }
        }
    }

    /// Returns false when there was nothing to remove.
    public func turnOff() throws -> Bool {
        // It never creates the home, and where it cannot take the lock, such as in a home that is missing or that this
        // user cannot write to, it goes on without it.
        if Files.exists(store.home) { try? Files.makeFolders(store.schedulerFolder) }
        return try whileLocked(orWithoutTheLock: true) {
            let wasLoaded = try launchctl.bootout(label)
            let hadFile = Files.exists(file)
            _ = try Files.removeTree(file)
            return wasLoaded || hadFile
        }
    }

    /// `scheduler/.lock`. `on` and `off` of one home hold it while they change the entry, so that they take turns.
    var lockFile: URL { store.schedulerFolder.appending(component: ".lock") }

    /// Tries the lock once, and returns 0 or the error. A test stands in for a file system without advisory locks.
    var tryLock: (Int32) -> Int32 = { flock($0, LOCK_EX | LOCK_NB) == 0 ? 0 : errno }

    /// Runs `body` while this call holds the lock, which closing the file gives back, also when the process ends.
    private func whileLocked<T>(orWithoutTheLock withoutIsFine: Bool, _ body: () throws -> T) throws -> T {
        let path = lockFile.path
        func withoutTheLock(_ problem: LockProblem) throws -> T {
            guard withoutIsFine else { throw SchedulerError.cannotLock(path: path, problem: problem) }
            return try body()
        }
        let descriptor = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return try withoutTheLock(openProblem(errno)) }
        defer { close(descriptor) }
        var info = stat()
        // A named pipe opens, and then refuses the lock as a file system without advisory locks does.
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return try withoutTheLock(openProblem(EFTYPE)) }
        let deadline = uptime().advanced(by: .seconds(lockWait))
        var waited = false
        while case let code = tryLock(descriptor), code != 0 {
            guard code == EWOULDBLOCK else {
                let problem = String(cString: strerror(code))
                guard [ENOTSUP, EOPNOTSUPP, ENOLCK].contains(code) else { return try withoutTheLock(.other(problem)) }
                // Moving the home would keep such a link, so the fix deletes it, and on then creates the folder in the home.
                if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: store.schedulerFolder.path) {
                    return try withoutTheLock(.folderLink(folder: store.schedulerFolder.path, target: target, reason: "lies on a file system that has no advisory locks"))
                }
                return try withoutTheLock(.noLocks(home: store.home.path, problem: problem))
            }
            guard uptime() < deadline else { throw SchedulerError.lockHeld(path: path, seconds: Int(lockWait)) }
            if !waited {
                onWait("Waiting up to \(Int(lockWait)) seconds for another jugi scheduler on or off of this home to end.")
                waited = true
            }
            sleep(0.05)
        }
        return try body()
    }

    /// What keeps this user from opening `.lock` as a file, found from what is there. `code` is the error of the open.
    private func openProblem(_ code: Int32) -> LockProblem {
        let folder = store.schedulerFolder.path
        let problem = String(cString: strerror(code))
        var info = stat()
        let exists = lstat(folder, &info) == 0
        let isLink = exists && info.st_mode & S_IFMT == S_IFLNK
        let isFolder = stat(folder, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        // 0 when this user can create and delete names in the folder, else the error that says why not.
        let denied = !isFolder ? ENOTDIR : access(folder, W_OK | X_OK) == 0 ? 0 : errno
        // Following such a link, chmod would change a folder outside the home, so the fix deletes the link.
        if isLink, denied != 0 {
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: folder)) ?? ""
            return .folderLink(folder: folder, target: target, reason: "is not a folder that you can write to")
        }
        if !isFolder { return exists ? .notAFolder(folder: folder) : .other(problem) }
        // On a disk that is mounted read-only, neither chmod nor deleting helps.
        if denied == EROFS || code == EROFS { return .other(String(cString: strerror(EROFS))) }
        let unwritable = denied == 0 ? nil : folder
        guard lstat(lockFile.path, &info) == 0 else { return denied == EACCES ? .unwritableFolder(folder: folder, problem: problem) : .other(problem) }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: return .unusableLock(reason: "it is a symbolic link, which jugi does not follow there", unwritableFolder: unwritable)
        case S_IFDIR: return .unusableLock(reason: "it is a folder", unwritableFolder: unwritable)
        case S_IFREG where code == EACCES: return .unusableLock(reason: "you cannot open it to read and write", unwritableFolder: unwritable)
        case S_IFREG: return .other(problem)
        default: return .unusableLock(reason: "it is neither a file nor a folder", unwritableFolder: unwritable)
        }
    }

    public func check() -> SchedulerCheck {
        let now = clock()
        return store.schedulerCheck(userHome: userHome, now: now, launchd: launchctl.state(label))
    }
}

extension Store {
    /// The check of `jugi scheduler status` with launchd's answer about this home's label given, so that a caller that
    /// must not wait for launchctl, such as the menu bar app, can ask it elsewhere.
    public func schedulerCheck(userHome: URL, now: Date, launchd: LaunchdState) -> SchedulerCheck {
        var health = schedulerHealth(userHome: userHome, now: now)
        if launchd == .notLoaded {
            switch health {
            case .off: break
            case .ok: health = .broken([.notLoaded])
            case .broken(let faults): health = .broken(faults + [.notLoaded])
            }
        }
        return SchedulerCheck(
            label: LaunchdEntry.label(home: home, userHome: userHome), file: LaunchdEntry.file(home: home, userHome: userHome).path,
            health: health, launchd: launchd, program: (try? launchdEntry(userHome: userHome))?.program, heartbeat: heartbeat()
        )
    }
}

/// `path` without `.`, `..`, and repeated slashes when that names the same file, so that the entry does not depend on
/// the folders that `..` passes through. Through a link, `..` may lead elsewhere, and then the path stays as it is.
func withoutDots(_ path: String) -> String {
    let lexical = lexicalPath(path, relativeTo: "/")
    var before = stat(), after = stat()
    guard path.hasPrefix("/"), stat(path, &before) == 0, stat(lexical, &after) == 0,
          before.st_dev == after.st_dev, before.st_ino == after.st_ino else { return path }
    return lexical
}
