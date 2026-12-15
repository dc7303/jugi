import Foundation

/// The files under one jugi home:
///
///     arrangement.json
///     jobs/<job-id>/job.json
///     jobs/<job-id>/prompt.md
///     jobs/<job-id>/place.json
///     runs/<job-id>/.lock
///     runs/<job-id>/<run-id>/run.json
public struct Store: Sendable {
    public let home: URL

    public init(home: URL) {
        self.home = URL(fileURLWithPath: lexicalPath(home.absoluteURL.path, relativeTo: "/"), isDirectory: true)
    }

    /// `$JUGI_HOME`, or `~/.jugi` when the variable is unset or empty.
    public static func home(environment: [String: String], userHome: URL, currentDirectory: URL) -> URL {
        guard let path = environment["JUGI_HOME"], !path.isEmpty else {
            return userHome.appending(component: ".jugi", directoryHint: .isDirectory)
        }
        return URL(fileURLWithPath: lexicalPath(path, relativeTo: currentDirectory.path), isDirectory: true)
    }

    /// The ids of the folders under `jobs/` that hold a `job.json`, in order.
    public func jobIDs() throws -> [JobID] {
        try Files.names(in: jobsFolder)
            .compactMap { try? JobID($0) }
            .filter { Files.exists(jobFile($0)) }
            .sorted()
    }

    public func loadJob(_ id: JobID) throws -> Job {
        let url = jobFile(id)
        guard let data = try Files.read(url) else { throw JugiError.jobNotFound(id) }
        let job = try decode(Job.self, from: data, at: url)
        guard job.id == id else {
            throw JugiError.invalidFile(path: url.path, problem: "Its id \(job.id) does not match its folder \(id).")
        }
        return job
    }

    public func loadPrompt(_ id: JobID) throws -> String {
        let url = promptFile(id)
        guard let data = try Files.read(url) else { throw JugiError.missingPrompt(id) }
        guard let prompt = String(data: data, encoding: .utf8) else {
            throw JugiError.invalidFile(path: url.path, problem: "It is not UTF-8 text.")
        }
        return prompt
    }

    func save(_ job: Job) throws {
        try write(job.json, readableAs: Job.self, to: jobFile(job.id))
    }

    func savePrompt(_ prompt: String, of id: JobID) throws {
        try Files.write(Data(prompt.utf8), to: promptFile(id))
    }

    /// The run folders of a job, oldest first. A folder without `run.json` is a claim that never started.
    public func runIDs(of job: JobID) throws -> [RunID] {
        try RunListing.runIDs(in: runsFolder(of: job))
    }

    /// nil when the run folder has no `run.json`.
    public func loadRun(_ id: RunID, of job: JobID) throws -> Run? {
        let url = runFile(id, of: job)
        guard let data = try Files.read(url) else { return nil }
        let run = try decode(Run.self, from: data, at: url)
        guard run.id == id, run.jobID == job else {
            throw JugiError.invalidFile(path: url.path, problem: "Its id or jobId does not match its folder.")
        }
        return run
    }

    public enum Claim: Equatable, Sendable {
        case claimed
        case alreadyClaimed
    }

    /// Creating the run folder is the claim. A second claim of the same id finds the folder and gets `.alreadyClaimed`.
    /// The job's runs folder and the run folder are created from the home down without following a symbolic link below
    /// it, so a link there throws `LinkInTheWay`, and nothing is created behind it.
    public func claimRun(_ id: RunID, of job: JobID) throws -> Claim {
        let runs = runsFolder(of: job)
        guard let folder = try Files.openFolder(runs, below: home, creating: true) else { throw Files.failure(runs.path, ENOENT) }
        defer { close(folder) }
        return try Files.makeFolder(id.rawValue, in: folder, path: runFolder(id, of: job).path) ? .claimed : .alreadyClaimed
    }

    /// Writes `run.json` into a folder that `claimRun` created.
    public func saveRun(_ run: Run) throws {
        try write(run.json, readableAs: Run.self, to: runFile(run.id, of: run.jobID))
    }

    /// Refuses a value whose file would not read back, so no value can leave a file behind that jugi cannot read.
    func write<T: Decodable>(_ json: JSONValue, readableAs type: T.Type, to url: URL) throws {
        let data = Data((json.serialized(expandedLevels: 1) + "\n").utf8)
        do {
            _ = try decode(type, from: data, at: url)
        } catch JugiError.invalidFile(_, let problem) {
            throw JugiError.refusedToWrite(path: url.path, problem: problem)
        }
        try Files.write(data, to: url)
    }

    public func lock(of job: JobID) -> JobLock {
        JobLock(url: runsFolder(of: job).appending(component: ".lock"), home: home)
    }

    /// What to do about a symbolic link at `link`, which keeps runs of `job` from creating their folders or the lock
    /// file, then `next`, such as "run jugi run nightly again". A link at `runs/` or `runs/<job-id>/` takes the claims of
    /// the fire times that ran with it, so the fix pauses the jobs that the scheduler would run again until it is gone.
    func runLinkFix(_ link: String, of job: JobID, then next: String? = nil) -> String {
        let rm = shellCommand(["rm", link])
        guard link != lock(of: job).url.path else { return "Delete the link with \(rm)" + (next.map { ", then \($0)." } ?? ".") }
        let paused = enabledJobs(withRunsAt: link, of: job).map(\.rawValue)
        let folder = Files.folder(behindLink: link)
        var text = folder == nil ? "The link leads to no folder. " : ""
        text += paused.isEmpty ? "Delete the link with \(rm)." : "Run \(shellCommand(["jugi", "pause"] + paused)) first, then delete the link with \(rm)."
        if let folder { text += " To keep the runs that it leads to, put their folder in its place with \(shellCommand(["mv", folder, link]))." }
        let last = (paused.isEmpty ? [] : ["run \(shellCommand(["jugi", "resume"] + paused))"]) + [next].compactMap { $0 }
        if !last.isEmpty { text += " Then \(last.joined(separator: ", and "))." }
        return text + " To keep the runs on another disk, link the whole jugi home instead."
    }

    /// The enabled jobs whose runs a link at `link` holds: each one for `runs/`, `job` for its `runs/<job-id>/`, and none
    /// for any other path.
    func enabledJobs(withRunsAt link: String, of job: JobID) -> [JobID] {
        let runs = runsFolder(of: job)
        let ids = link == runs.path ? [job] : link == runs.deletingLastPathComponent().path ? (try? jobIDs()) ?? [job] : []
        return ids.filter { (try? loadJob($0))?.enabled == true }
    }

    /// Calls `read`, which reads the runs of `job`, with whether a run holds the job lock. A run takes the lock before
    /// it writes its record, so a run that started during the read may have written a record with no outcome after
    /// the first look at the lock. Without a second look, that run would count as interrupted, so when the lock was
    /// taken during the read, this calls `read` again with true.
    public func readRuns<T>(of job: JobID, _ read: (_ lockHeld: Bool) throws -> T) throws -> T {
        let lock = lock(of: job)
        let heldBefore = try lock.isHeld()
        let value = try read(heldBefore)
        guard !heldBefore, try lock.isHeld() else { return value }
        return try read(true)
    }

    /// Reads the run folder names, then only as many of the newest `run.json` files as the status rules need.
    public func status(of job: Job, now: Date, calendar: Calendar) throws -> JobStatus {
        try readRuns(of: job.id) { try status(of: job, lockHeld: $0, now: now, calendar: calendar) }
    }

    private func status(of job: Job, lockHeld: Bool, now: Date, calendar: Calendar) throws -> JobStatus {
        var failure: (any Error)?
        let runs = try runIDs(of: job.id).reversed().lazy.compactMap { id -> Run? in
            guard failure == nil else { return nil }
            do {
                return try loadRun(id, of: job.id)
            } catch {
                failure = error
                return nil
            }
        }
        let status = JobStatus(job: job, runs: runs, lockHeld: lockHeld, now: now, calendar: calendar)
        if let failure { throw failure }
        return status
    }

    var jobsFolder: URL { home.appending(component: "jobs", directoryHint: .isDirectory) }

    func jobFolder(_ id: JobID) -> URL { jobsFolder.appending(component: id.rawValue, directoryHint: .isDirectory) }

    func jobFile(_ id: JobID) -> URL { jobFolder(id).appending(component: "job.json") }

    func promptFile(_ id: JobID) -> URL { jobFolder(id).appending(component: "prompt.md") }

    func placeFile(_ id: JobID) -> URL { jobFolder(id).appending(component: "place.json") }

    func runsFolder(of job: JobID) -> URL {
        home.appending(components: "runs", job.rawValue, directoryHint: .isDirectory)
    }

    public func runFolder(_ id: RunID, of job: JobID) -> URL {
        runsFolder(of: job).appending(component: id.rawValue, directoryHint: .isDirectory)
    }

    func runFile(_ id: RunID, of job: JobID) -> URL { runFolder(id, of: job).appending(component: "run.json") }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, at url: URL) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch let error as NewerSchemaVersion {
            throw JugiError.newerFile(path: url.path, schemaVersion: error.version)
        } catch let error as DecodingError {
            throw JugiError.invalidFile(path: url.path, problem: error.problem)
        } catch {
            throw JugiError.invalidFile(path: url.path, problem: "\(error)")
        }
    }
}

/// `path` made absolute against `base`, with `.`, `..`, repeated slashes, and a trailing slash removed by their
/// spelling. It reads nothing from the file system, so it never drops a leading `/private` or follows a link.
public func lexicalPath(_ path: String, relativeTo base: String) -> String {
    var parts: [Substring] = []
    for part in ((path.hasPrefix("/") ? "" : base + "/") + path).split(separator: "/") where part != "." {
        if part == ".." { _ = parts.popLast() } else { parts.append(part) }
    }
    return "/" + parts.joined(separator: "/")
}
