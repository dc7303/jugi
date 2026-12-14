import Foundation

/// How `jugi open` starts a run's agent again: in the job's working folder, with the terminal's environment and
/// the job's `env` on top. A job whose `env` moves the agent's config folder keeps its sessions there.
public struct Reopening: Equatable, Sendable {
    /// The executable's name first, as a person types it.
    public var arguments: [String]
    public var workingFolder: String
    public var environment: [String: String]
    /// The names that the job's `env` sets, sorted. A printed command carries none of their values.
    public var jobEnvNames: [String]

    public init(session sessionID: String, of adapter: any AgentAdapter, for job: JobSettings, terminal: [String: String]) {
        arguments = [adapter.executableName] + adapter.resumeArguments(sessionID: sessionID)
        workingFolder = job.cwd
        environment = terminal.merging(job.env) { _, job in job }
        jobEnvNames = job.env.keys.sorted()
    }

    /// Looked up on the `PATH` of `environment`, which the job's `env` may set, as for a run.
    public var executable: String? {
        lookUp(arguments[0], onPath: environment["PATH"])
    }

    /// What `jugi open --print` adds on standard error, or nil when the job has no `env`. It names variables
    /// and never shows a value.
    public var printNotice: String? {
        guard !jobEnvNames.isEmpty else { return nil }
        return "This command leaves out the variables that the job's env sets: \(jobEnvNames.joined(separator: ", ")). "
            + "jugi open without --print sets them for the agent."
    }
}
