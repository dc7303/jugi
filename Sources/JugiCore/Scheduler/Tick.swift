import Foundation

public struct DetachedCommand: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]

    public init(executable: String, arguments: [String], environment: [String: String]) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }
}

public struct JobTick: Equatable, Sendable {
    public let id: JobID
    /// nil when the job or its runs could not be read.
    public internal(set) var decision: FireDecision?
    public internal(set) var pid: Int32?
    public internal(set) var problem: String?
}

public struct TickReport: Equatable, Sendable {
    public internal(set) var jobs: [JobTick] = []
    /// Every problem, in the order the tick met it.
    public internal(set) var problems: [String] = []
    /// False when the tick could not do its own work: write the heartbeat, list the jobs, or start a due run. A
    /// problem that belongs to one job, or to retention, leaves it true.
    public internal(set) var passed = true
    /// True when the heartbeat could not be written because the disk is full.
    public internal(set) var diskFull = false

    /// The exit code of `jugi tick`. Only the exit code can say that the disk is full, because tick.log lies on it.
    public var exitCode: Int32 { passed ? 0 : diskFull ? Tick.diskFullExitCode : 1 }
}

public struct Tick {
    public var store: Store
    public var now: Date
    public var calendar: Calendar
    /// The jugi executable each due run starts as `<program> run <job> --scheduled-for <fire time>`.
    public var program: String
    /// The tick's environment. Each run gets it with `JUGI_HOME` set to this home, so the run reads the same home.
    public var environment: [String: String]
    /// Starts a command in a session of its own and returns its process id without waiting for it.
    public var start: (DetachedCommand) throws -> Int32

    public static let tickLogLimit = 512 * 1024
    public static let diskFullExitCode: Int32 = 2

    public init(
        store: Store, now: Date, calendar: Calendar, program: String, environment: [String: String],
        start: @escaping (DetachedCommand) throws -> Int32
    ) {
        self.store = store
        self.now = now
        self.calendar = calendar
        self.program = program
        self.environment = environment
        self.start = start
    }

    /// Each job's decision. It reads files and changes nothing.
    public func plan() -> TickReport {
        var report = TickReport()
        for id in jobIDs({ report.problems.append($0); report.passed = false }) {
            guard let (entry, _) = decide(id) else { continue }
            if let problem = entry.problem { report.problems.append(problem) }
            report.jobs.append(entry)
        }
        return report
    }

    /// `warn` gets each problem as it happens, and the tick goes on with the other jobs.
    public func run(warn: (String) -> Void) -> TickReport {
        var report = TickReport()
        func problem(_ text: String) {
            report.problems.append(text)
            warn(text)
        }
        do {
            try rotateTickLog()
        } catch {
            problem("Cannot rotate the tick log: \(error)")
        }
        do {
            try store.writeHeartbeat(now: now, entry: environment[LaunchdEntry.idVariable])
        } catch {
            problem("Cannot write the heartbeat: \(error)")
            report.passed = false
            report.diskFull = Files.isDiskFull(error)
        }
        var loaded: [Job] = []
        for id in jobIDs({ problem($0); report.passed = false }) {
            guard let decided = decide(id) else { continue }
            var entry = decided.entry
            if let job = decided.job { loaded.append(job) }
            if case .due(let fire)? = entry.decision {
                let command = runCommand(id, fire)
                do {
                    entry.pid = try start(command)
                } catch {
                    entry.problem = "\(id): Cannot start \(command.executable): \(error)"
                    report.passed = false
                }
            }
            if let text = entry.problem { problem(text) }
            report.jobs.append(entry)
        }
        if retentionIsDue() { retain(loaded, problem) }
        return report
    }

    private func jobIDs(_ problem: (String) -> Void) -> [JobID] {
        do {
            return try store.jobIDs()
        } catch {
            problem("Cannot list the jobs: \(error)")
            return []
        }
    }

    private func decide(_ id: JobID) -> (entry: JobTick, job: Job?)? {
        let job: Job
        do {
            job = try store.loadJob(id)
        } catch JugiError.jobNotFound {
            return nil
        } catch {
            return (JobTick(id: id, problem: "\(id): \(error)"), nil)
        }
        do {
            return (JobTick(id: id, decision: try store.fireDecision(for: job, now: now, calendar: calendar)), job)
        } catch {
            return (JobTick(id: id, problem: "\(id): \(error)"), job)
        }
    }

    private func runCommand(_ id: JobID, _ fire: Date) -> DetachedCommand {
        var environment = environment
        environment["JUGI_HOME"] = store.home.path
        return DetachedCommand(
            executable: program, arguments: ["run", id.rawValue, "--scheduled-for", isoDate.format(fire)], environment: environment
        )
    }

    /// Copied and emptied, not moved: a run that is still going writes to the tick.log of the tick that started it,
    /// and after a second move that file would have no name.
    private func rotateTickLog() throws {
        let log = open(store.tickLog.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard log >= 0 else {
            // A link in its place is the person's choice, and launchd writes behind it.
            if errno == ENOENT || errno == ELOOP { return }
            throw Files.failure(store.tickLog.path)
        }
        defer { close(log) }
        var info = stat()
        guard fstat(log, &info) == 0 else { throw Files.failure(store.tickLog.path) }
        guard info.st_size > Self.tickLogLimit else { return }
        try Files.write(FileHandle(fileDescriptor: log, closeOnDealloc: false).readToEnd() ?? Data(), to: store.oldTickLog)
        guard ftruncate(log, 0) == 0 else { throw Files.failure(store.tickLog.path) }
    }

    private func retentionIsDue() -> Bool {
        guard let last = store.time(in: store.retentionFile) else { return true }
        let age = now.timeIntervalSince(last)
        return age >= 86_400 || age < 0
    }

    private func retain(_ jobs: [Job], _ problem: (String) -> Void) {
        do {
            try store.writeTime(now, to: store.retentionFile)
        } catch {
            problem("Cannot record the retention pass, so nothing was deleted: \(error)")
            return
        }
        var links: Set<String> = []
        /// Says once for each link that the pass skips what lies behind it, and returns false for any other error.
        func skipped(_ error: any Error) -> Bool {
            guard let link = error as? LinkInTheWay else { return false }
            if links.insert(link.path).inserted {
                problem("Retention skipped what lies behind \(link.path), because it is a symbolic link.")
            }
            return true
        }
        for job in jobs {
            do {
                for run in try store.expiredRuns(of: job, now: now, calendar: calendar) {
                    _ = try Files.removeTree(store.runFolder(run, of: job.id), below: store.home)
                }
                for run in try store.runsWithExpiredLogs(of: job, now: now, calendar: calendar) {
                    do {
                        try store.deleteLogs(of: run, of: job.id)
                    } catch {
                        // A link in place of a run folder holds the claim of its fire time, so it stays.
                        guard skipped(error) else { throw error }
                    }
                }
            } catch {
                if !skipped(error) { problem("\(job.id): Retention stopped: \(error)") }
            }
        }
        do {
            for leftover in try store.expiredLeftovers(now: now) {
                do {
                    _ = try Files.removeTree(leftover, below: store.home)
                } catch {
                    guard skipped(error) else { throw error }
                }
            }
        } catch {
            problem("Retention of leftover files stopped: \(error)")
        }
    }
}

extension JobTick {
    init(id: JobID, decision: FireDecision? = nil, problem: String? = nil) {
        self.id = id
        self.decision = decision
        self.problem = problem
    }
}

extension Store {
    var retentionFile: URL { schedulerFolder.appending(component: "retention") }

    var oldTickLog: URL { schedulerFolder.appending(component: "tick.log.old") }
}

/// Starts `command` in a session of its own, with standard input and output at /dev/null and standard error shared
/// with this process, and returns its process id without waiting for it.
public func startDetached(_ command: DetachedCommand) throws -> Int32 {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addinherit_np(&actions, 2)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
    var all = ~sigset_t(0)
    posix_spawnattr_setsigdefault(&attributes, &all)
    var none = sigset_t(0)
    posix_spawnattr_setsigmask(&attributes, &none)

    let argv = ([command.executable] + command.arguments).map { strdup($0) } + [nil]
    let envp = command.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { (argv + envp).forEach { free($0) } }
    var pid: pid_t = 0
    let code = posix_spawn(&pid, command.executable, &actions, &attributes, argv, envp)
    guard code == 0 else { throw Files.failure(command.executable, code) }
    return pid
}
