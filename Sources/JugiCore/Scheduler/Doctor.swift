import Foundation

public enum EnvironmentCheck: Equatable, Sendable {
    /// `modes` says how the shell was started, such as `/bin/zsh -l -i`. It is empty when no dry run would start an
    /// agent or a command.
    case read(modes: [String])
    case failed(String)
    case notChecked

    public var passed: Bool {
        if case .failed = self { false } else { true }
    }
}

/// The enabled jobs that share one agent, or that all run commands, and one `env`. The dry run of the first job speaks
/// for the others. A command job's dry run has no login to check.
public struct AgentCheck: Equatable, Sendable {
    public enum Finding: Equatable, Sendable {
        case wouldStart(CommandRecord)
        case wouldEnd(Outcome)
        case dryRunFailed(String)
    }

    public let agent: Agent
    public let jobs: [JobID]
    public let finding: Finding

    public var passed: Bool {
        if case .wouldStart = finding { true } else { false }
    }
}

public enum JobAttention: Equatable, Sendable {
    case needsAttention(JobID, runID: RunID, block: Block, endedAt: Date)
    /// The job's files cannot be read. The problem names the file, and for a job it ends with what fixes it. The id is
    /// nil when the jobs cannot be listed.
    case unreadable(JobID?, problem: String)
    /// No run folder of the job can be created in `folder`. The problem names the folder and ends with what fixes it.
    case cannotCreateRuns(JobID, folder: String, problem: String)

    /// True when no run of the job can start, rather than the job waiting for a person.
    public var cannotRun: Bool {
        if case .needsAttention = self { false } else { true }
    }

    public var id: JobID? {
        switch self {
        case .needsAttention(let id, _, _, _): id
        case .unreadable(let id, _): id
        case .cannotCreateRuns(let id, _, _): id
        }
    }
}

extension Store {
    /// The enabled jobs, and each job that needs attention or cannot run, in id order.
    public func jobChecks(now: Date, calendar: Calendar) -> (enabled: [Job], attention: [JobAttention]) {
        let ids: [JobID]
        do {
            ids = try jobIDs()
        } catch {
            let text = "\(error)".trimmingCharacters(in: .whitespacesAndNewlines)
            return ([], [.unreadable(nil, problem: (text.hasSuffix(".") ? text : text + ".") + " " + jobsFolderFix(jobsFolder.path))])
        }
        var enabled: [Job] = []
        var attention: [JobAttention] = []
        for id in ids {
            do {
                let job = try loadJob(id)
                if job.enabled { enabled.append(job) }
                // Its status reads the same folder, and the fix for the folder comes first.
                if let (folder, problem) = runsFolderProblem(of: id) {
                    attention.append(.cannotCreateRuns(id, folder: folder, problem: problem))
                } else if case .needsAttention(let runID, let block, let endedAt) = try status(of: job, now: now, calendar: calendar) {
                    attention.append(.needsAttention(id, runID: runID, block: block, endedAt: endedAt))
                }
            } catch JugiError.jobNotFound {
                continue
            } catch {
                attention.append(.unreadable(id, problem: withFix(error)))
            }
        }
        return (enabled, attention)
    }
}

extension Store {
    /// Why no run folder of the job can be created, or nil when one can. A run creates nothing behind a symbolic link
    /// below the home, so a link at `runs/`, at the job's runs folder, or at its lock file stops every run. The runner
    /// creates the job's runs folder and the folders above it when they are missing, so the nearest one that exists
    /// must be a folder that this user can write to.
    func runsFolderProblem(of id: JobID) -> (folder: String, problem: String)? {
        let runs = runsFolder(of: id)
        for link in [runs.deletingLastPathComponent(), runs, lock(of: id).url] where Files.isLink(link) {
            return (link.path, "No run of \(id) can start, because \(link.path) is a symbolic link, and jugi run creates nothing behind one. \(runLinkFix(link.path, of: id))")
        }
        var folder = runs.path
        var info = stat()
        // stat also fails below a folder that cannot be searched.
        while stat(folder, &info) != 0, folder != "/" {
            folder = (folder as NSString).deletingLastPathComponent
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            return (folder, "No run of \(id) can start, because \(folder) is not a folder. Move it away, and the next run creates the folder.")
        }
        guard access(folder, W_OK | X_OK) != 0 else { return nil }
        let code = errno
        // chmod cannot make a folder on a disk mounted read-only writable.
        let fix = code == EROFS ? "Fix that problem." : "Fix it with \(shellCommand(["chmod", "u+rwx", folder]))."
        return (folder, "No run of \(id) can start, because jugi cannot create its run folders in \(folder): \(String(cString: strerror(code))). \(fix)")
    }
}

/// The text of an error about a job's file, ending with what fixes it.
private func withFix(_ error: any Error) -> String {
    let text = "\(error)".trimmingCharacters(in: .whitespacesAndNewlines)
    switch error as? JugiError {
    case .invalidFile?, .newerFile?, .missingPrompt?:
        // Their text ends with the fix.
        return text
    default:
        return (text.last.map { ".!?".contains($0) } == true ? text : text + ".") + " Fix or remove that file."
    }
}

public struct DoctorReport: Equatable, Sendable {
    public let scheduler: SchedulerCheck
    public let environment: EnvironmentCheck
    public let agents: [AgentCheck]
    public let jobs: [JobAttention]

    public var passed: Bool { scheduler.passed && environment.passed && agents.allSatisfy(\.passed) && jobs.isEmpty }

    public var exitCode: Int32 { passed ? 0 : 1 }
}

public struct Doctor {
    public var control: SchedulerControl
    public var calendar: Calendar
    /// `Runner.dryRun` of a manual run of the job.
    public var dryRun: (JobID) throws -> DryRunReport

    public init(control: SchedulerControl, calendar: Calendar, dryRun: @escaping (JobID) throws -> DryRunReport) {
        self.control = control
        self.calendar = calendar
        self.dryRun = dryRun
    }

    public func run() -> DoctorReport {
        let scheduler = control.check()
        let (enabled, jobs) = control.store.jobChecks(now: control.clock(), calendar: calendar)
        var groups: [(key: AgentAndEnv, jobs: [JobID])] = []
        for job in enabled {
            let key = AgentAndEnv(agent: job.settings.agent, env: job.settings.env)
            if let index = groups.firstIndex(where: { $0.key == key }) {
                groups[index].jobs.append(job.id)
            } else {
                groups.append((key, [job.id]))
            }
        }
        let agents = groups.map { AgentCheck(agent: $0.key.agent, jobs: $0.jobs, finding: finding($0.jobs[0])) }
        return DoctorReport(scheduler: scheduler, environment: environment(agents), agents: agents, jobs: jobs)
    }

    private func finding(_ id: JobID) -> AgentCheck.Finding {
        do {
            switch try dryRun(id) {
            case .wouldStart(let record): return .wouldStart(record)
            case .wouldEnd(let outcome): return .wouldEnd(outcome)
            case .notStarted(let reason): return .dryRunFailed("The dry run of \(id) did not start: \(reason).")
            }
        } catch {
            return .dryRunFailed("\(error)")
        }
    }

    private func environment(_ agents: [AgentCheck]) -> EnvironmentCheck {
        var modes: [String] = []
        var read = false
        for agent in agents {
            switch agent.finding {
            case .wouldEnd(.failed(_, let message)) where message.hasPrefix(Self.shellFailure):
                return .failed(message)
            case .wouldStart(let record):
                read = true
                if !modes.contains(record.shell) { modes.append(record.shell) }
            case .wouldEnd:
                // The runner reads the login shell before every other step that can end a dry run.
                read = true
            case .dryRunFailed:
                break
            }
        }
        return read ? .read(modes: modes) : .notChecked
    }

    /// How the runner's message starts when it cannot read the login shell. A test pins it to the runner.
    static let shellFailure = "jugi could not read the environment of your login shell"
}

private struct AgentAndEnv: Equatable {
    let agent: Agent
    let env: [String: String]
}
