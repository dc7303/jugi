import Foundation

/// The files a run writes into its folder next to `run.json`.
public enum RunFile: String, CaseIterable, Sendable {
    /// What the runner started. Written just before the agent or the command starts.
    case command = "command.json"
    /// The agent's standard output.
    case events = "events.jsonl"
    /// The agent's standard error.
    case stderr = "stderr.log"
    /// Everything the precheck printed.
    case precheck = "precheck.log"
    /// Everything a command job's command printed, standard output and standard error in the order written.
    case output = "output.log"
}

extension RunFile {
    /// The empty file that retention leaves in a run folder in place of this file, created before the file is deleted.
    var deletedMark: String { rawValue + ".deleted" }
}

extension Store {
    public func url(of file: RunFile, in run: RunID, of job: JobID) -> URL {
        runFolder(run, of: job).appending(component: file.rawValue)
    }

    /// Whether retention deleted `file` of `run` after the job's `logDays`: the file is gone, and its mark is there.
    public func logWasDeleted(_ file: RunFile, in run: RunID, of job: JobID) -> Bool {
        !Files.exists(url(of: file, in: run, of: job)) && Files.exists(runFolder(run, of: job).appending(component: file.deletedMark))
    }

    /// Whether the agent of `run` started, or the command of a command job. The runner writes `command.json` just
    /// before it starts either, and retention leaves its mark when it deletes it.
    public func agentStarted(in run: RunID, of job: JobID) -> Bool {
        Files.exists(url(of: .command, in: run, of: job)) || Files.exists(runFolder(run, of: job).appending(component: RunFile.command.deletedMark))
    }

    func jobExists(_ id: JobID) -> Bool {
        Files.exists(jobFile(id))
    }

    /// Deletes what a run created for a job that `jugi rm` removed after the run loaded it, and nothing else:
    /// the run's folder, then the lock file while `lock` holds it, then the job's runs folder when it is empty.
    /// It never touches `jobs/`, so a job added again under the same id keeps its definition, and it deletes nothing
    /// behind a symbolic link below the home.
    func discardClaim(_ run: RunID, of job: JobID, holding lock: HeldJobLock?) throws {
        _ = try Files.removeTree(runFolder(run, of: job), below: home)
        if lock != nil { _ = try Files.removeTree(self.lock(of: job).url, below: home) }
        _ = try Files.removeEmptyFolder(runsFolder(of: job), below: home)
    }
}

/// The contents of `command.json`. It names the job's environment variables and never holds a value of one.
public struct CommandRecord: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var cwd: String
    public var jobEnvNames: [String]
    /// How the shell that supplied the environment was started, such as `/bin/zsh -l -i`.
    public var shell: String

    public var json: JSONValue {
        .object([
            ("schemaVersion", .int(currentSchemaVersion)),
            ("executable", .string(executable)),
            ("arguments", .array(arguments.map(JSONValue.string))),
            ("cwd", .string(cwd)),
            ("jobEnv", .array(jobEnvNames.map(JSONValue.string))),
            ("shell", .string(shell)),
        ])
    }
}
