import Foundation

public struct RunLimits: Sendable {
    public var shell: Duration = .seconds(20)
    public var loginCheck: Duration = .seconds(30)
    public var precheck: Duration = .seconds(120)
    /// How long a stopped process group gets between SIGTERM and SIGKILL.
    public var stopGrace: Duration = .seconds(5)
    /// nil gives the agent, or the command of a command job, the job's `timeoutMinutes`.
    public var agent: Duration?

    public init() {}
}

/// What became of a request to run a job.
public enum RunReport: Equatable, Sendable {
    /// Nothing ran and nothing was recorded.
    case notStarted(NotStarted)
    /// The run's final record: a skip, or a run that ended.
    case recorded(Run)
}

public enum NotStarted: Equatable, Sendable {
    /// A scheduled run of a job that is not enabled.
    case paused
    /// A scheduled run for a fire time at or before `armedAt`: the job was added, resumed, or rescheduled since.
    case beforeArmedAt
    /// Another attempt already claimed this fire time.
    case alreadyClaimed
    /// `jugi rm` removed the job while this run was starting.
    case jobGone
}

public enum DryRunReport: Equatable, Sendable {
    case notStarted(NotStarted)
    /// The run would end before the agent or the command starts.
    case wouldEnd(Outcome)
    case wouldStart(CommandRecord)
}

/// Runs one job and records it under the store. The scheduler and the menu bar start runs through `jugi run`,
/// which calls this.
public struct Runner {
    public var store: Store
    public var account: UserAccount
    /// Only `SSH_AUTH_SOCK` is taken from it.
    public var callerEnvironment: [String: String]
    public var now: () -> Date
    /// Waits the given number of seconds. Tests move their clock forward instead.
    var sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    public var limits: RunLimits
    /// Lets SIGINT, SIGTERM, and SIGHUP stop the run and record it as interrupted. They are watched for the
    /// whole process, so set this only in a process that runs one job.
    public var stopsOnSignals: Bool

    public init(
        store: Store, account: UserAccount, callerEnvironment: [String: String], now: @escaping () -> Date,
        limits: RunLimits = RunLimits(), stopsOnSignals: Bool = false
    ) {
        self.store = store
        self.account = account
        self.callerEnvironment = callerEnvironment
        self.now = now
        self.limits = limits
        self.stopsOnSignals = stopsOnSignals
    }

    /// The outcome of a run that SIGINT, SIGTERM, or SIGHUP stopped.
    public static let interrupted = Outcome.failed(exitCode: nil, message: "interrupted")

    /// `onStart` gets the record once the run holds the job lock and has written `run.json`. A symbolic link in place
    /// of the job's runs folders or its lock file stops the run with an error that names the link.
    public func run(_ id: JobID, trigger: Trigger, onStart: (Run) -> Void = { _ in }) throws -> RunReport {
        let (job, _) = try loadJobAndPrompt(id)
        if let reason = Self.whySchedulerWouldNotStart(job, trigger) { return .notStarted(reason) }
        do {
            return try start(job, trigger: trigger, onStart: onStart)
        } catch let link as LinkInTheWay {
            throw JugiError.fileSystem(
                path: link.path,
                problem: "It is a symbolic link, and jugi run creates nothing behind one, so the run did not start. \(store.runLinkFix(link.path, of: id, then: "run jugi run \(id) again"))"
            )
        }
    }

    /// A scheduled run goes on only for a fire time that the scheduler could find due: its job is enabled and was
    /// armed before that time. nil when it goes on.
    private static func whySchedulerWouldNotStart(_ job: Job, _ trigger: Trigger) -> NotStarted? {
        guard case .scheduled(let fireTime) = trigger else { return nil }
        if !job.enabled { return .paused }
        return job.armedAt < fireTime ? nil : .beforeArmedAt
    }

    /// Step one. `jugi rm` deletes `job.json` before `prompt.md`, so a prompt that went with its job means that
    /// the job was removed.
    private func loadJobAndPrompt(_ id: JobID) throws -> (job: Job, prompt: String) {
        let job = try store.loadJob(id)
        do {
            return (job, try store.loadPrompt(id))
        } catch JugiError.missingPrompt where !store.jobExists(id) {
            throw JugiError.jobNotFound(id)
        }
    }

    /// The run from its claim on. `job` is what step one loaded, which `jugi rm` may have removed since.
    func start(_ job: Job, trigger: Trigger, onStart: (Run) -> Void) throws -> RunReport {
        let id = job.id
        let claimed: RunID?
        do {
            claimed = try claim(id, trigger)
        } catch {
            // jugi rm deletes the runs folder, so creating a run folder in it fails while or after it runs.
            guard store.jobExists(id) else { return .notStarted(.jobGone) }
            throw error
        }
        guard var runID = claimed else { return .notStarted(.alreadyClaimed) }
        defer { discardIfNeverStarted(runID, of: id) }
        let taken: HeldJobLock?
        do {
            taken = try store.lock(of: id).tryAcquire()
        } catch {
            // jugi rm removes the lock file's folder, so taking the lock fails once it has run.
            guard store.jobExists(id) else { return try leaveNothing(runID, of: id, holding: nil) }
            throw error
        }
        guard let held = taken else {
            guard store.jobExists(id) else { return try leaveNothing(runID, of: id, holding: nil) }
            return try .recorded(recordSkip(.overlap, runID, job, trigger))
        }
        defer { held.release() }

        let current: Job
        let prompt: String
        do {
            current = try store.loadJob(id)
            prompt = try store.loadPrompt(id)
        } catch JugiError.jobNotFound {
            return try leaveNothing(runID, of: id, holding: held)
        }
        // The tick found the fire time due a moment ago. A person may have changed the job since.
        if let reason = Self.whySchedulerWouldNotStart(current, trigger) {
            try store.discardClaim(runID, of: id, holding: nil)
            return .notStarted(reason)
        }
        if case .scheduled(let fireTime) = trigger, let reason = try skipReason(runID, of: current, firingAt: fireTime) {
            return try .recorded(recordSkip(reason, runID, current, trigger))
        }

        let supervisor = try Supervisor(stopGrace: limits.stopGrace, watchingSignals: stopsOnSignals)
        if case .manual = trigger { runID = try sortedLast(runID, of: id) }
        leaveTheSecondOfArming(current)
        let settings = current.settings
        var run = Run(
            id: runID, jobID: id, trigger: trigger, startedAt: now().wholeSeconds, pid: getpid(),
            agent: settings.agent, model: settings.model, effort: settings.effort
        )
        try store.saveRun(run)
        onStart(run)

        let reading = execute(settings, prompt: prompt, runID: runID, of: id, supervisor: supervisor)
        // A person may have paused, resumed, or rescheduled the job while it ran. Only a block must count after that.
        if case .blocked = reading.outcome { leaveTheSecondOfArming((try? store.loadJob(id)) ?? current) }
        run.ending = Run.Ending(at: now().wholeSeconds, outcome: reading.outcome)
        run.sessionID = reading.sessionID
        run.costUSD = reading.costUSD
        run.tokens = reading.tokens
        try store.saveRun(run)
        return .recorded(run)
    }

    /// Status counts a run only when it ended after `armedAt`, and both are whole seconds. While the clock is still in
    /// the second in which the job was armed, this waits for the next one: at most a second, and not at all when
    /// `armedAt` is further ahead, as after the clock was set back.
    private func leaveTheSecondOfArming(_ job: Job) {
        let wait = job.armedAt.addingTimeInterval(1).timeIntervalSince(now())
        if wait > 0, wait <= 1 { self.sleep(wait) }
    }

    /// Steps one, five, six, and seven, without claiming or writing anything.
    public func dryRun(_ id: JobID, trigger: Trigger) throws -> DryRunReport {
        let (job, prompt) = try loadJobAndPrompt(id)
        if let reason = Self.whySchedulerWouldNotStart(job, trigger) { return .notStarted(reason) }
        let supervisor = try Supervisor(stopGrace: limits.stopGrace, watchingSignals: false)
        do throws(Stop) {
            let launch = try prepare(job.settings, supervisor: supervisor)
            let folder = store.runFolder(runID(for: trigger), of: id)
            return .wouldStart(launch.record(launch.invocation(for: job.settings, prompt: prompt, runFolder: folder)))
        } catch {
            return .wouldEnd(error.outcome)
        }
    }

    /// Steps five to ten. Every failure is an outcome of the run.
    private func execute(_ settings: JobSettings, prompt: String, runID: RunID, of id: JobID, supervisor: Supervisor) -> AgentReading {
        do throws(Stop) {
            let launch = try prepare(settings, supervisor: supervisor)
            try precheck(settings, launch, log: store.url(of: .precheck, in: runID, of: id), supervisor: supervisor)
            guard let adapter = launch.adapter else {
                return try startCommand(settings, command: prompt, launch, runID: runID, of: id, supervisor: supervisor)
            }
            return try startAgent(settings, prompt: prompt, adapter, launch, runID: runID, of: id, supervisor: supervisor)
        } catch {
            return AgentReading(outcome: error.outcome)
        }
    }

    /// Steps five to seven, and the working folder. A command job has no agent to find or to check the login of.
    private func prepare(_ settings: JobSettings, supervisor: Supervisor) throws(Stop) -> Launch {
        let shell = LoginShell(account: account, caller: callerEnvironment, timeLimit: limits.shell)
        let environment: RunEnvironment
        let interactiveProblem: String?
        switch shell.capture(with: supervisor) {
        case .success(let captured):
            environment = RunEnvironment(shell: captured.variables, shellMode: captured.mode, job: settings.env)
            interactiveProblem = captured.interactiveProblem
        case .failure(let problem):
            if supervisor.interrupted { throw Stop(Self.interrupted) }
            throw Stop(.failed(exitCode: nil, message: "jugi could not read the environment of your login shell: \(problem). Check that \(shellCommand([account.shell, "-l", "-i", "-c", "true"])) finishes by itself in a terminal."))
        }

        let adapter = settings.agent.adapter
        var executable = "/bin/sh"
        if let adapter {
            guard let found = environment.executable(named: adapter.executableName) else {
                let missing = "\(adapter.executableName) is not on the PATH of your login shell."
                guard let interactiveProblem else {
                    throw Stop(.failed(exitCode: nil, message: "\(missing) Install it, or add its folder to PATH in your shell's startup files."))
                }
                throw Stop(.failed(exitCode: nil, message: "\(missing) \(interactiveProblem), so jugi read the environment of \(environment.shellMode), which skips the startup files that only an interactive shell reads. Check that \(shellCommand([account.shell, "-l", "-i", "-c", "true"])) finishes by itself in a terminal."))
            }
            executable = found
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: settings.cwd, isDirectory: &isFolder), isFolder.boolValue else {
            throw Stop(.failed(exitCode: nil, message: "The working folder \(settings.cwd) does not exist. Create it, or choose another one with jugi edit --cwd."))
        }
        let launch = Launch(adapter: adapter, executable: executable, environment: environment, cwd: settings.cwd, jobEnvNames: settings.env.keys.sorted())

        guard !supervisor.checkSignals() else { throw Stop(Self.interrupted) }
        guard let adapter else { return launch }
        // The output names the account, so it stays in memory and only the login state is read from it.
        let command = switch adapter.loginCheckStream {
        case .output: launch.command(adapter.loginCheckArguments, output: .capture)
        case .error: launch.command(adapter.loginCheckArguments, output: .discard, errors: .capture)
        }
        let check = try? supervisor.run(command, limit: limits.loginCheck)
        if check?.stoppedBy == .interrupt { throw Stop(Self.interrupted) }
        if let check, check.stoppedBy == nil, adapter.readLoginCheck(status: check.status, output: check.output) == .loggedOut {
            let checkCommand = ([adapter.executableName] + adapter.loginCheckArguments).joined(separator: " ")
            throw Stop(.blocked(adapter.loginBlock(detail: "\(checkCommand) says it is not logged in.")))
        }
        return launch
    }

    /// Step eight.
    private func precheck(_ settings: JobSettings, _ launch: Launch, log: URL, supervisor: Supervisor) throws(Stop) {
        guard let precheck = settings.precheck else { return }
        guard !supervisor.checkSignals() else { throw Stop(Self.interrupted) }
        let command = ChildCommand(
            executable: "/bin/sh", arguments: ["-c", precheck], environment: launch.environment.variables,
            workingFolder: launch.cwd, output: .file(log), errors: nil
        )
        let result: ChildResult
        do {
            result = try supervisor.run(command, limit: limits.precheck)
        } catch {
            throw Stop(.failed(exitCode: nil, message: "jugi could not start the precheck: \(error)"))
        }
        let on = platformName(precheck)
        switch (result.stoppedBy, result.status) {
        case (.interrupt?, _):
            throw Stop(Self.interrupted)
        case (.timeLimit?, _):
            throw Stop(.blocked(Block(reason: .precheck, on: on, detail: "The precheck did not finish within \(limits.precheck.inSeconds).")))
        case (nil, .code(0)):
            return
        case (nil, let status):
            let last = lastLine(of: log)
            let ending = status.code.map { "exited with code \($0)" } ?? "was stopped by a signal"
            throw Stop(.blocked(Block(reason: .precheck, on: on, detail: last.isEmpty ? "The precheck \(ending) and printed nothing." : last)))
        }
    }

    /// Steps nine and ten.
    private func startAgent(
        _ settings: JobSettings, prompt: String, _ adapter: any AgentAdapter, _ launch: Launch, runID: RunID, of id: JobID, supervisor: Supervisor
    ) throws(Stop) -> AgentReading {
        guard !supervisor.checkSignals() else { throw Stop(Self.interrupted) }
        let folder = store.runFolder(runID, of: id)
        let invocation = adapter.invocation(for: settings, prompt: prompt, runFolder: folder)
        let events = store.url(of: .events, in: runID, of: id)
        let stderr = store.url(of: .stderr, in: runID, of: id)
        let result: ChildResult
        do {
            for (name, contents) in invocation.files { try Files.write(contents, to: folder.appending(component: name)) }
            let record = launch.record(invocation).json.serialized(expandedLevels: 1) + "\n"
            try Files.write(Data(record.utf8), to: store.url(of: .command, in: runID, of: id))
            var command = launch.command(invocation.arguments, output: .file(events), errors: .file(stderr))
            command.input = .data(invocation.stdin)
            result = try supervisor.run(command, limit: limits.agent ?? Self.agentLimit(minutes: settings.timeoutMinutes))
        } catch {
            throw Stop(.failed(exitCode: nil, message: "jugi could not start \(launch.executable): \(error)"))
        }
        var reading = adapter.read(
            status: result.status,
            events: (try? Data(contentsOf: events)) ?? Data(),
            stderr: (try? Data(contentsOf: stderr)) ?? Data(),
            job: id,
            settings: settings
        )
        // A block that the agent reported stands, however its process ended after it.
        if case .blocked = reading.outcome { return reading }
        switch result.stoppedBy {
        case .timeLimit?: reading.outcome = .timedOut
        case .interrupt?: reading.outcome = Self.interrupted
        case nil: break
        }
        return reading
    }

    /// Steps nine and ten of a command job. Its standard output and standard error go to one file, in the order written.
    private func startCommand(_ settings: JobSettings, command: String, _ launch: Launch, runID: RunID, of id: JobID, supervisor: Supervisor) throws(Stop) -> AgentReading {
        guard !supervisor.checkSignals() else { throw Stop(Self.interrupted) }
        let invocation = launch.invocation(for: settings, prompt: command, runFolder: store.runFolder(runID, of: id))
        let output = store.url(of: .output, in: runID, of: id)
        let result: ChildResult
        do {
            let record = launch.record(invocation).json.serialized(expandedLevels: 1) + "\n"
            try Files.write(Data(record.utf8), to: store.url(of: .command, in: runID, of: id))
            let child = launch.command(invocation.arguments, output: .file(output), errors: nil)
            result = try supervisor.run(child, limit: limits.agent ?? Self.agentLimit(minutes: settings.timeoutMinutes))
        } catch {
            throw Stop(.failed(exitCode: nil, message: "jugi could not start \(launch.executable): \(error)"))
        }
        switch (result.stoppedBy, result.status) {
        case (.timeLimit?, _):
            return AgentReading(outcome: .timedOut)
        case (.interrupt?, _):
            return AgentReading(outcome: Self.interrupted)
        case (nil, .code(0)):
            let last = lastLine(of: output)
            return AgentReading(outcome: .succeeded(summary: last.isEmpty ? "The command printed nothing." : last))
        case (nil, let status):
            let tail = lastLines(of: output, count: 3)
            let ending = switch status {
            case .code(let code): "exited with code \(code)"
            case .signal(let signal): "was stopped by signal \(signal)"
            }
            return AgentReading(outcome: .failed(exitCode: status.code, message: tail.isEmpty ? "The command \(ending) and printed nothing." : tail))
        }
    }

    /// The kernel's timer waits at most 2^31 - 1 seconds, about 68 years, so a job that allows more minutes than that
    /// gets that wait, which no agent reaches.
    static func agentLimit(minutes: Int) -> Duration {
        minutes <= Int(Int32.max) / 60 ? .seconds(60 * minutes) : .seconds(Int32.max)
    }

    private func claim(_ id: JobID, _ trigger: Trigger) throws -> RunID? {
        guard case .scheduled = trigger else { return try claimManual(id) }
        let runID = runID(for: trigger)
        return try store.claimRun(runID, of: id) == .claimed ? runID : nil
    }

    /// A manual id has a random suffix, so a collision only calls for another draw.
    private func claimManual(_ id: JobID) throws -> RunID {
        for _ in 1...5 {
            let runID = runID(for: .manual)
            if try store.claimRun(runID, of: id) == .claimed { return runID }
        }
        throw JugiError.fileSystem(path: store.runsFolder(of: id).path, problem: "Every new run id jugi drew was taken. Try again.")
    }

    /// Status takes the run whose id sorts last as the newest, and a manual id is the second of its claim and a
    /// random suffix. So a run can sort before a run that ran before it: one that claimed in the same second, or one
    /// that claimed and ran while this run was between its claim and the lock. No run can start or end while this run
    /// holds the lock, so it looks then, and when it sorts before a run that counts, it claims a new id once the clock
    /// has left that run's second. A clock behind that second, as after it was set back, leaves the id as it is.
    private func sortedLast(_ runID: RunID, of id: JobID) throws -> RunID {
        let after = try store.runIDs(of: id).reversed().prefix { $0 > runID }
        guard let newest = after.first(where: { countsTowardStatus($0, of: id) }) else { return runID }
        let clock = now()
        let second = RunID.scheduled(for: clock).timeText
        guard second >= newest.timeText else { return runID }
        if second == newest.timeText { self.sleep(clock.wholeSeconds.addingTimeInterval(1).timeIntervalSince(clock)) }
        try store.discardClaim(runID, of: id, holding: nil)
        return try claimManual(id)
    }

    /// Status passes over skipped runs and claims that never started. A record it cannot read may count.
    private func countsTowardStatus(_ other: RunID, of id: JobID) -> Bool {
        do {
            guard let run = try store.loadRun(other, of: id) else { return false }
            if case .skipped? = run.outcome { return false }
            return true
        } catch {
            return true
        }
    }

    private func runID(for trigger: Trigger) -> RunID {
        switch trigger {
        case .scheduled(let fireTime): .scheduled(for: fireTime)
        case .manual: .manual(startedAt: now())
        }
    }

    /// Why the fire time has nothing left to do, judged by the newest run that was not skipped. A newer run already
    /// ran. An older run that ended at or after the fire time was going when the tick read it, and so was one whose
    /// block counts, or the tick would not have found the time due.
    private func skipReason(_ runID: RunID, of job: Job, firingAt fireTime: Date) throws -> SkipReason? {
        for other in try store.runIDs(of: job.id).reversed() {
            let run: Run?
            do {
                run = try store.loadRun(other, of: job.id)
            } catch {
                guard other > runID else { throw error }
                return .stale
            }
            // A claim that never started.
            guard let run else { continue }
            if case .skipped? = run.outcome { continue }
            // A manual run that started after the fire time sorts after it, and running now would hide it from status.
            if other > runID { return .stale }
            // This run holds the lock, so a run with no outcome died, and status ends it when it started.
            let endedAt = run.endedAt ?? run.startedAt
            if endedAt >= fireTime { return .overlap }
            if endedAt > job.armedAt, case .blocked? = run.outcome { return .overlap }
            return nil
        }
        return nil
    }

    private func recordSkip(_ reason: SkipReason, _ runID: RunID, _ job: Job, _ trigger: Trigger) throws -> Run {
        let at = now().wholeSeconds
        let run = Run(
            id: runID, jobID: job.id, trigger: trigger, startedAt: at, ending: Run.Ending(at: at, outcome: .skipped(reason)),
            pid: getpid(), agent: job.settings.agent, model: job.settings.model, effort: job.settings.effort
        )
        try store.saveRun(run)
        return run
    }

    /// A run that stops on an error after its claim and before it writes `run.json` deletes its folder, so nothing is
    /// left of it. The error that stopped it is the one to report, so a failure to delete goes unreported.
    private func discardIfNeverStarted(_ runID: RunID, of id: JobID) {
        guard Files.exists(store.runFolder(runID, of: id)), !Files.exists(store.runFile(runID, of: id)) else { return }
        try? store.discardClaim(runID, of: id, holding: nil)
    }

    /// A run that claims after `jugi rm` finished must leave it finished.
    private func leaveNothing(_ runID: RunID, of id: JobID, holding lock: HeldJobLock?) throws -> RunReport {
        try store.discardClaim(runID, of: id, holding: lock)
        return .notStarted(.jobGone)
    }
}

/// The last line of a file that is not blank, as a precheck's block records it.
public func lastLine(of file: URL) -> String {
    lastLines(of: file, count: 1)
}

/// The last lines of a file that are not blank, joined into one line. A precheck or a command can print without end,
/// so this reads from the end and keeps at most 64 KiB, of which a longer line keeps its end.
func lastLines(of file: URL, count: Int) -> String {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
    defer { try? handle.close() }
    let window: UInt64 = 64 << 10
    func read(_ range: Range<UInt64>) -> Data? {
        guard (try? handle.seek(toOffset: range.lowerBound)) != nil else { return nil }
        return try? handle.read(upToCount: range.count)
    }
    var end = (try? handle.seekToEnd()) ?? 0
    while end > 0 {
        let start = end - min(end, window)
        guard let data = read(start..<end) else { return "" }
        guard let last = data.lastIndex(where: { $0 != 0x20 && !(0x09...0x0D).contains($0) }) else {
            end = start
            continue
        }
        end = start + UInt64(last - data.startIndex) + 1
        let from = end - min(end, window)
        guard let tail = read(from..<end) else { return "" }
        // A window that starts inside a character drops that character's remaining bytes.
        return lastLines(of: from == 0 ? tail : tail.drop(while: { $0 & 0xC0 == 0x80 }), count: count)
    }
    return ""
}

/// What steps five to seven found: the agent or the command to start, and the environment to start it in.
private struct Launch {
    /// nil for a command job, whose `executable` is `/bin/sh`.
    var adapter: (any AgentAdapter)?
    var executable: String
    var environment: RunEnvironment
    var cwd: String
    var jobEnvNames: [String]

    func command(_ arguments: [String], output: ChildCommand.Output, errors: ChildCommand.Output? = .discard) -> ChildCommand {
        ChildCommand(executable: executable, arguments: arguments, environment: environment.variables, workingFolder: cwd, output: output, errors: errors)
    }

    /// A command job's prompt is its command, and nothing goes on its standard input.
    func invocation(for settings: JobSettings, prompt: String, runFolder: URL) -> AgentInvocation {
        adapter?.invocation(for: settings, prompt: prompt, runFolder: runFolder) ?? AgentInvocation(arguments: ["-c", prompt], stdin: Data())
    }

    func record(_ invocation: AgentInvocation) -> CommandRecord {
        CommandRecord(executable: executable, arguments: invocation.arguments, cwd: cwd, jobEnvNames: jobEnvNames, shell: environment.shellMode)
    }
}

/// Ends a run early with an outcome.
private struct Stop: Error {
    let outcome: Outcome

    init(_ outcome: Outcome) {
        self.outcome = outcome
    }
}
