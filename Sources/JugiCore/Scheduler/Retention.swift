import Foundation

extension Store {
    /// The run folders of `job` that retention deletes, oldest first. A run folder outlives both `historyDays` and
    /// `catchUpMinutes`, so deleting a claim never makes its fire time due again.
    public func expiredRuns(of job: Job, now: Date, calendar: Calendar) throws -> [RunID] {
        let old = try runs(of: job, olderThan: job.settings.historyDays, now: now)
        guard !old.isEmpty else { return [] }
        let decisive = try runsThatDecideStatus(of: job, now: now, calendar: calendar)
        return old.filter { !decisive.contains($0) }
    }

    /// The runs of `job` whose logs retention deletes, oldest first: the runs older than `logDays` and `catchUpMinutes`
    /// whose folder a pass has not finished, except the run that is going and the run that the job needs attention for.
    /// The menu bar app explains a precheck's block from its log, and `jugi logs` shows what the agent did before it
    /// was blocked, so those logs stay until a pause, a resume, or a newer run clears the block.
    public func runsWithExpiredLogs(of job: Job, now: Date, calendar: Calendar) throws -> [RunID] {
        let old = try runs(of: job, olderThan: job.settings.logDays, now: now)
        guard !old.isEmpty, let runs = try Files.openFolder(runsFolder(of: job.id), below: home) else { return [] }
        defer { close(runs) }
        // One look at each old folder, as listing them all at every pass takes seconds for a job that runs every minute.
        // A link in place of a run folder fails the look, so the pass names it.
        let unfinished = old.filter { faccessat(runs, "\($0.rawValue)/\(logsDeleted)", F_OK, AT_SYMLINK_NOFOLLOW_ANY) != 0 }
        guard !unfinished.isEmpty else { return [] }
        let kept: RunID? = switch try status(of: job, now: now, calendar: calendar) {
        case .running(let run): run.id
        case .needsAttention(let runID, _, _): runID
        case .idle, .paused: nil
        }
        return unfinished.filter { $0 != kept }
    }

    /// Deletes everything in the folder of `run` but `run.json` and the marks of deleted logs. Before it deletes a log
    /// that a reader looks for, it leaves the log's mark, so a reader can tell a log that retention deleted from one that
    /// the run never wrote. Once nothing else is left, it leaves `logs.deleted`, so later passes pass over the folder. A
    /// pass that stops halfway leaves each log either in place or gone with its mark, and the next pass deletes what is
    /// left.
    public func deleteLogs(of run: RunID, of job: JobID) throws {
        let marks = Dictionary(uniqueKeysWithValues: RunFile.allCases.map { ($0.rawValue, $0.deletedMark) })
        let kept = Set(marks.values).union(["run.json", logsDeleted])
        try Files.removeEntries(of: runFolder(run, of: job), below: home, marks: marks, done: logsDeleted) { !kept.contains($0) }
    }

    /// Files and folders that an interrupted write left more than a day before `now`, sorted by path. Only the folders
    /// whose leftovers would otherwise stay are searched: a leftover in a run folder goes with its run folder.
    public func expiredLeftovers(now: Date) throws -> [URL] {
        let dayAgo = now.addingTimeInterval(-86_400)
        let folders = try [jobsFolder, schedulerFolder] + jobIDs().map { jobFolder($0) }
        return try folders.flatMap { folder in
            try Files.names(in: folder).filter(isTemporaryName).compactMap { name in
                let leftover = folder.appending(component: name)
                var info = stat()
                guard lstat(leftover.path, &info) == 0 else { return nil }
                let modified = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
                return Date(timeIntervalSince1970: modified) < dayAgo ? leftover : nil
            }
        }.sorted { $0.path < $1.path }
    }

    /// The runs of `job` older than both `days` and `catchUpMinutes`, oldest first. The run of a fire time that the
    /// scheduler may still catch up may not have started yet, or may be writing its first `run.json`.
    private func runs(of job: Job, olderThan days: Int, now: Date) throws -> ArraySlice<RunID> {
        let kept = max(Double(days) * 86_400, Double(job.settings.catchUpMinutes) * 60)
        let cutoff = RunID.scheduled(for: now.addingTimeInterval(-kept)).timeText
        return try runIDs(of: job.id).prefix { $0.timeText < cutoff }
    }

    /// The run that is going, and the last run that the status shows before it. Deleting either one could change the
    /// status, such as clearing `needsAttention`.
    private func runsThatDecideStatus(of job: Job, now: Date, calendar: Calendar) throws -> Set<RunID> {
        let status = try status(of: job, now: now, calendar: calendar)
        guard case .running(let going) = status else { return Set([status.lastRunID].compactMap { $0 }) }

        var failure: (any Error)?
        let older = try runIDs(of: job.id).reversed().lazy.drop { $0 >= going.id }.compactMap { id -> Run? in
            guard failure == nil else { return nil }
            do {
                return try loadRun(id, of: job.id)
            } catch {
                failure = error
                return nil
            }
        }
        let before = JobStatus(job: job, runs: older, lockHeld: false, now: now, calendar: calendar)
        if let failure { throw failure }
        return Set([going.id, before.lastRunID].compactMap { $0 })
    }
}

/// The empty file that says that retention deleted every log of a run.
private let logsDeleted = "logs.deleted"

/// Whether `name` has the exact form that `Files.temporaryName` gives: `.<name>.<UUID>.tmp`, with the UUID in capitals.
private func isTemporaryName(_ name: String) -> Bool {
    guard name.hasPrefix("."), name.hasSuffix(".tmp") else { return false }
    let middle = name.dropFirst().dropLast(4)
    guard let dot = middle.lastIndex(of: "."), dot != middle.startIndex else { return false }
    let uuid = String(middle[middle.index(after: dot)...])
    return UUID(uuidString: uuid)?.uuidString == uuid
}

extension JobStatus {
    fileprivate var lastRunID: RunID? {
        switch self {
        case .needsAttention(let runID, _, _): runID
        case .paused(let last), .idle(let last, _): last?.runID
        case .running: nil
        }
    }
}
