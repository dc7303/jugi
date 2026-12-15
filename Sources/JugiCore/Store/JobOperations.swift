import Foundation

// The rules behind add, edit, pause, resume, and rm. The command line and the menu bar app both call these.

extension Store {
    /// An empty or blank name in `settings` becomes the id. With `heading`, the job gets a `place.json` that asks the menu
    /// bar panel to show it after the last job under that heading.
    public func addJob(
        _ id: JobID, settings: JobSettings, prompt: String, under heading: HeadingID? = nil, now: Date, calendar: Calendar
    ) throws -> Job {
        var settings = settings
        if settings.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { settings.name = id.rawValue }
        let job = try Job(id: id, enabled: true, armedAt: now.wholeSeconds, settings: checked(settings, now: now, calendar: calendar))
        try checkWorkingFolder(job.settings.cwd)
        try checkPrompt(prompt, of: job.settings)
        // The folder is filled under a temporary name and renamed into place, so a job appears whole or not at
        // all, and of two adds of one id the one that loses the rename changes nothing.
        try Files.makeFolders(jobsFolder)
        let staging = Files.temporaryName(for: jobFolder(id))
        try Files.makeFolders(staging)
        do {
            try Files.write(Data(prompt.utf8), to: staging.appending(component: promptFile(id).lastPathComponent))
            if let heading {
                let place = JSONValue.object([("heading", .string(heading.rawValue))]).serialized(expandedLevels: 1) + "\n"
                try Files.write(Data(place.utf8), to: staging.appending(component: placeFile(id).lastPathComponent))
            }
            try write(job.json, readableAs: Job.self, to: staging.appending(component: jobFile(id).lastPathComponent))
            guard try Files.moveIntoPlace(staging, at: jobFolder(id)) else {
                // Every job folder appears with its job.json, so a folder without one is what a removal left, or a
                // person deleted job.json. While a run holds the lock, the job is still running, as rm says.
                guard Files.exists(jobFile(id)) else {
                    if try lock(of: id).isHeld() { throw JugiError.jobRunning(id) }
                    throw JugiError.fileSystem(
                        path: jobFolder(id).path,
                        problem: "It holds no job.json, so it is what is left of a job named \(id) that was not removed completely. Remove it with jugi rm \(id), then add the job again."
                    )
                }
                throw JugiError.jobExists(id)
            }
        } catch {
            _ = try? Files.removeTree(staging)
            throw error
        }
        return job
    }

    /// Changes the settings `change` touches. A schedule that fires at different times moves `armedAt` to now,
    /// so fire times and runs of the old schedule stop counting. A nil `prompt` keeps the prompt, which is the command
    /// of a command job. A job keeps its kind, so the prompt of an agent never runs as a shell command.
    public func editJob(
        _ id: JobID, prompt: String? = nil, now: Date, calendar: Calendar, change: (inout JobSettings) throws -> Void
    ) throws -> Job {
        var job = try loadJob(id)
        var settings = job.settings
        try change(&settings)
        if (settings.agent == .command) != (job.settings.agent == .command) {
            throw JugiError.invalidSetting(
                field: "agent",
                problem: "\(id) runs \(kind(of: job.settings)), and a job keeps its kind. To run \(kind(of: settings)), remove it with jugi rm \(id) and add it again."
            )
        }
        settings = try checked(settings, now: now, calendar: calendar)
        if settings.cwd != job.settings.cwd { try checkWorkingFolder(settings.cwd) }
        if let prompt { try checkPrompt(prompt, of: settings) }
        if !settings.schedule.firesAtTheSameTimes(as: job.settings.schedule) { job.armedAt = now.wholeSeconds }
        job.settings = settings
        if let prompt { try savePrompt(prompt, of: id) }
        try save(job)
        return job
    }

    /// Also moves `armedAt` to now, which clears a `needsAttention` status. A run that ends blocked after the pause,
    /// such as one that a person starts while the job is paused, makes the job need attention again.
    public func pauseJob(_ id: JobID, now: Date) throws -> Job {
        var job = try loadJob(id)
        job.enabled = false
        job.armedAt = now.wholeSeconds
        try save(job)
        return job
    }

    /// Also moves `armedAt` to now, which clears a `needsAttention` status.
    public func resumeJob(_ id: JobID, now: Date) throws -> Job {
        var job = try loadJob(id)
        job.enabled = true
        job.armedAt = now.wholeSeconds
        try save(job)
        return job
    }

    /// What `removeJobOrLeftovers` removed.
    public enum Removal: Equatable, Sendable {
        /// The job and its runs.
        case job
        /// What was left of a job without `job.json`, such as after a removal that stopped halfway.
        case leftovers
    }

    /// Removes the job and its runs, or what is left of a job without `job.json`. Refuses with `jobRunning` while a
    /// run holds the job lock. A run that claims a folder meanwhile finds the job gone and deletes what it created,
    /// so this waits for such runs and deletes what they leave. It throws `changedWhileRemoving` when files still
    /// appear after that, and running it again removes whatever is left. It creates and deletes nothing outside the
    /// home: a job with a symbolic link on the way to its folders or at its lock file stays as it is, and the error
    /// names the link and says how to go on.
    public func removeJob(_ id: JobID) throws {
        _ = try removeJobOrLeftovers(id)
    }

    /// `removeJob`, telling a job from what was left of one.
    public func removeJobOrLeftovers(_ id: JobID) throws -> Removal {
        try removeJob(id, patience: .seconds(2))
    }

    /// `patience` bounds the wait for runs that claim a folder during the removal. `afterDeletingLockFile` runs
    /// between deleting the lock file and deleting the runs folder, and `afterOpeningLockFile` between opening the
    /// lock file and locking it, under the rules of `JobLock.tryAcquire(afterOpening:)`.
    func removeJob(
        _ id: JobID, patience: Duration, afterDeletingLockFile: () -> Void = {}, afterOpeningLockFile: @Sendable () -> Void = {}
    ) throws -> Removal {
        if let link = linkOnTheWay(to: id, stopped: false) { throw link }
        do {
            return try removeJobBelowTheHome(
                id, patience: patience, afterDeletingLockFile: afterDeletingLockFile, afterOpeningLockFile: afterOpeningLockFile
            )
        } catch let link as LinkInTheWay {
            // A link took the place of a folder or of the lock file while rm deleted.
            throw linkOnTheWay(to: id, stopped: true) ?? JugiError.fileSystem(
                path: link.path,
                problem: "It was a symbolic link while jugi rm removed \(id), and jugi rm deletes nothing behind one, so it stopped. Run jugi rm \(id) again to remove what is left."
            )
        }
    }

    private func removeJobBelowTheHome(
        _ id: JobID, patience: Duration, afterDeletingLockFile: () -> Void, afterOpeningLockFile: @Sendable () -> Void
    ) throws -> Removal {
        guard let held = try lockToRemove(id, afterOpening: afterOpeningLockFile) else { throw JugiError.jobNotFound(id) }
        defer { held.release() }
        let runs = runsFolder(of: id)
        let lock = lock(of: id)
        let removal: Removal = Files.exists(jobFile(id)) ? .job : .leftovers
        // Another removal deleted everything after this one looked, and this one created the lock file again.
        let nothingLeft = try removal == .leftovers && !Files.exists(jobFolder(id))
            && Files.names(in: runs) == [lock.url.lastPathComponent]
        // The definition goes first, so no new run can load the job. The lock file goes last, so no run
        // can take the lock while the records go. A run can still start once the lock file is gone.
        _ = try Files.removeTree(jobFile(id), below: home)
        let definitionGone = try Files.removeTree(jobFolder(id), below: home)
        try Files.removeEntries(of: runs, below: home) { $0 != lock.url.lastPathComponent }
        _ = try Files.removeTree(lock.url, below: home)
        afterDeletingLockFile()
        let runsGone = try Files.removeEmptyFolder(runs, below: home) || removeWhatStartingRunsLeave(of: id, patience: patience)
        guard runsGone, definitionGone else { throw JugiError.changedWhileRemoving(id) }
        if nothingLeft { throw JugiError.jobNotFound(id) }
        return removal
    }

    /// The error for a symbolic link on the way to the job's folders or at its lock file, or nil when there is none or
    /// nothing of the job is left. rm deletes nothing that it reaches through a link, and taking the job lock through
    /// one would create the lock file behind it, so it leaves such a job as it is. A link at `jobs/` or `runs/` holds
    /// the other jobs too, so the fix removes the job's folders by hand, and waits for its runs, because rm -r would
    /// delete the folder of a run that is going. The fix for a link at `runs/<job-id>/` pauses an enabled job first, as
    /// `runLinkFix` does. `stopped` says that rm found the link after it began to delete.
    private func linkOnTheWay(to id: JobID, stopped: Bool) -> JugiError? {
        let own = [jobFolder(id), runsFolder(of: id)].filter { Files.exists($0) || Files.isLink($0) }
        guard !own.isEmpty else { return nil }
        let shared = [jobsFolder, runsFolder(of: id).deletingLastPathComponent()]
        let onTheWay = [jobsFolder, jobFolder(id), shared[1], runsFolder(of: id), lock(of: id).url]
        guard let link = onTheWay.first(where: Files.isLink) else { return nil }
        let rm = shellCommand(["rm", link.path])
        let paused = enabledJobs(withRunsAt: link.path, of: id)
        let fix = shared.contains(link)
            ? "jugi show \(id) says whether a run of it is going. When none is, remove the job by hand, such as with \(shellCommand(["rm", "-r"] + own.map(\.path)))."
            : paused.isEmpty
            ? "Delete the link with \(rm), then run jugi rm \(id) again."
            : "Run \(shellCommand(["jugi", "pause"] + paused.map(\.rawValue))) first, then delete the link with \(rm). Then run jugi rm \(id) again."
        return JugiError.fileSystem(
            path: link.path,
            problem: "It is a symbolic link, and jugi rm deletes nothing behind one, so \(stopped ? "it stopped" : "it left \(id) as it was"). \(fix)"
        )
    }

    /// The job lock, or nil when the job is gone. Another removal deletes `job.json` and then the job folder right after
    /// it takes the lock, so a lock that stays held while the job folder stays belongs to a run, also when a person
    /// deleted `job.json` by hand.
    private func lockToRemove(_ id: JobID, afterOpening: @Sendable () -> Void) throws -> HeldJobLock? {
        let runs = runsFolder(of: id)
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(250))
        while true {
            guard Files.exists(jobFolder(id)) || Files.exists(runs) else { return nil }
            do {
                // The lock file lives in the runs folder, which a job that never ran does not have yet.
                if let held = try lock(of: id).tryAcquire(creatingFolders: true, afterOpening: afterOpening) { return held }
                guard Files.exists(jobFolder(id)) else { return nil }
            } catch JugiError.fileSystem where !Files.exists(runs) && ContinuousClock.now < deadline {
                // Another removal deleted the runs folder meanwhile.
            }
            guard ContinuousClock.now < deadline else { throw JugiError.jobRunning(id) }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    /// Waits until the runs folder is gone, and deletes what is in it each time it holds the lock while `job.json`
    /// is still gone. Returns false when the folder is still there after `patience`. A job added again under the
    /// same id owns the folder from then on.
    private func removeWhatStartingRunsLeave(of id: JobID, patience: Duration) throws -> Bool {
        let runs = runsFolder(of: id)
        let lock = lock(of: id)
        let deadline = ContinuousClock.now.advanced(by: patience)
        while ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.005)
            guard Files.exists(runs), !Files.exists(jobFile(id)) else { return true }
            let taken: HeldJobLock?
            do {
                taken = try lock.tryAcquire()
            } catch JugiError.fileSystem where !Files.exists(runs) {
                return true
            }
            // A run holds the lock until it has deleted what it created.
            guard let held = taken else { continue }
            defer { held.release() }
            guard !Files.exists(jobFile(id)) else { return true }
            try Files.removeEntries(of: runs, below: home) { $0 != lock.url.lastPathComponent }
            _ = try Files.removeTree(lock.url, below: home)
            if try Files.removeEmptyFolder(runs, below: home) { return true }
        }
        return false
    }

    private func checked(_ settings: JobSettings, now: Date, calendar: Calendar) throws -> JobSettings {
        let settings = try settings.checked()
        guard settings.schedule.nextFire(after: now, in: calendar) != nil else {
            throw JugiError.scheduleNeverFires(settings.schedule.expression)
        }
        return settings
    }

    private func checkWorkingFolder(_ path: String) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else {
            throw JugiError.invalidSetting(field: "cwd", problem: "The working folder \(path) does not exist. Create it, or choose another folder.")
        }
        guard isFolder.boolValue else {
            throw JugiError.invalidSetting(field: "cwd", problem: "\(path) is a file, not a folder. Choose the folder the job runs in.")
        }
    }

    private func checkPrompt(_ prompt: String, of settings: JobSettings) throws {
        guard prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        throw settings.agent == .command ? JugiError.emptyCommand : JugiError.emptyPrompt
    }

    private func kind(of settings: JobSettings) -> String {
        settings.agent == .command ? "a command" : settings.agent.rawValue
    }
}

extension Date {
    var wholeSeconds: Date { Date(timeIntervalSince1970: (timeIntervalSince1970).rounded(.down)) }
}
