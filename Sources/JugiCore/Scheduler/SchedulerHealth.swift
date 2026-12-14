import Foundation

public enum SchedulerHealth: Equatable, Sendable {
    /// No entry file for this home.
    case off
    case ok
    case broken([SchedulerFault])

    public init(faults: [SchedulerFault]) {
        self = faults.isEmpty ? .ok : .broken(faults)
    }
}

public enum SchedulerFault: Equatable, Sendable {
    /// The entry file exists but cannot be read as a jugi entry. `problem` says why.
    case entryUnreadable(path: String, problem: String)
    /// The entry's program is not an executable file at an absolute path.
    case programMissing(path: String)
    /// The heartbeat is missing, unreadable, or more than 150 seconds before or after now. `last` is the time it holds.
    case heartbeatStale(last: Date?)
    /// A tick cannot write the heartbeat, because this user cannot write to `folder`, the scheduler folder.
    case heartbeatUnwritable(folder: String, problem: String)
    /// A tick cannot list the jobs in `folder`, so it starts no run. ``jobsFolderFix(_:)`` gives the fix.
    case jobsUnreadable(folder: String, problem: String)
    /// Only a check that asks launchd can find this.
    case notLoaded
}

/// What fixes a jobs folder that jugi cannot list: one that this user cannot read, or something that is not a folder.
public func jobsFolderFix(_ folder: String) -> String {
    var info = stat()
    if stat(folder, &info) == 0, info.st_mode & S_IFMT != S_IFDIR {
        return "Move \(folder) away, and jugi add creates the folder."
    }
    return "Make \(folder) a folder that you can read, such as with \(shellCommand(["chmod", "u+rwx", folder]))."
}

extension Store {
    /// Reads the entry file, the program path inside it, and the heartbeat, and checks the two folders without which a
    /// tick fails. It starts no process, so the menu bar app can call it every few seconds.
    public func schedulerHealth(userHome: URL, now: Date) -> SchedulerHealth {
        var faults: [SchedulerFault] = []
        let file = LaunchdEntry.file(home: home, userHome: userHome).path
        do {
            guard let entry = try launchdEntry(userHome: userHome) else { return .off }
            if !isExecutableFile(entry.program) { faults.append(.programMissing(path: entry.program)) }
        } catch JugiError.invalidFile(_, let problem), JugiError.fileSystem(_, let problem) {
            faults.append(.entryUnreadable(path: file, problem: problem))
        } catch {
            faults.append(.entryUnreadable(path: file, problem: "\(error)"))
        }
        let last = heartbeat()
        if last.map({ abs(now.timeIntervalSince($0)) > 150 }) ?? true { faults.append(.heartbeatStale(last: last)) }
        // A tick exits with 1 for either, which jugi scheduler status reads from launchd. Found here, they do not wait
        // for the heartbeat to grow old, and the tick creates a missing scheduler folder.
        let scheduler = schedulerFolder.path
        if access(scheduler, W_OK | X_OK) != 0, case let code = errno, code != ENOENT {
            faults.append(.heartbeatUnwritable(folder: scheduler, problem: String(cString: strerror(code))))
        }
        do {
            _ = try jobIDs()
        } catch JugiError.fileSystem(let path, let problem) {
            faults.append(.jobsUnreadable(folder: path, problem: problem))
        } catch {
            faults.append(.jobsUnreadable(folder: jobsFolder.path, problem: "\(error)"))
        }
        return SchedulerHealth(faults: faults)
    }

    /// Writes `scheduler/heartbeat`: the time of this tick, one line in ISO 8601 UTC, and on a second line the id of the
    /// launchd entry that started the tick, when it has one.
    public func writeHeartbeat(now: Date, entry: String? = nil) throws {
        try writeLines([isoDate.format(now)] + (entry.map { [$0] } ?? []), to: heartbeatFile)
    }

    /// The time in `scheduler/heartbeat`, or nil when the file is missing or does not hold one.
    public func heartbeat() -> Date? {
        heartbeatRecord()?.time
    }

    /// The time and the entry id in `scheduler/heartbeat`, from one read. `entry` is nil for a tick that no entry with
    /// an id started, such as one that a person ran.
    public func heartbeatRecord() -> (time: Date, entry: String?)? {
        guard let lines = lines(in: heartbeatFile), let time = lines.first.flatMap({ try? isoDate.parse($0) }) else { return nil }
        return (time, lines.dropFirst().first)
    }

    var heartbeatFile: URL { schedulerFolder.appending(component: "heartbeat") }

    func writeTime(_ date: Date, to file: URL) throws {
        try writeLines([isoDate.format(date)], to: file)
    }

    /// The time on the first line of `file`.
    func time(in file: URL) -> Date? {
        lines(in: file)?.first.flatMap { try? isoDate.parse($0) }
    }

    private func writeLines(_ lines: [String], to file: URL) throws {
        try Files.makeFolders(file.deletingLastPathComponent())
        try Files.write(Data(lines.map { $0 + "\n" }.joined().utf8), to: file)
    }

    /// The lines of `file` that hold more than white space, or nil when it is missing or cannot be read.
    private func lines(in file: URL) -> [String]? {
        guard let data = try? Files.read(file) else { return nil }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

func isExecutableFile(_ path: String) -> Bool {
    var info = stat()
    return path.hasPrefix("/") && stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && access(path, X_OK) == 0
}
