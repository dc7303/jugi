import Foundation
import os
import JugiCore
import Testing

private let addedAt = utc("2026-12-08T09:00:00Z")
private let jobID = try! JobID("daily-report")
private let gitHubLogin = Block(reason: .authentication, on: "GitHub CLI", detail: "gh auth login")

private struct Fixture {
    let folder: URL
    var home: URL { folder.appending(component: "home", directoryHint: .isDirectory) }
    var store: Store { Store(home: home) }

    func settings(_ schedule: CronSchedule = .daily(at: try! TimeOfDay(parsing: "10:00"))) -> JobSettings {
        JobSettings(name: "Daily report", schedule: schedule, cwd: folder.path)
    }

    @discardableResult
    func add(_ id: JobID = jobID, at now: Date = addedAt) throws -> Job {
        try store.addJob(id, settings: settings(), prompt: "Summarize yesterday.", now: now, calendar: utcCalendar)
    }

    func mode(_ relativePath: String) throws -> Int {
        let path = home.appending(path: relativePath).path
        return try (FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as! NSNumber).intValue
    }

    func writeRun(_ run: Run) throws {
        #expect(try store.claimRun(run.id, of: run.jobID) == .claimed)
        try store.saveRun(run)
    }

    func status(at now: Date) throws -> JobStatus {
        try store.status(of: store.loadJob(jobID), now: now, calendar: utcCalendar)
    }
}

private func blockedRun(at minute: Date) -> Run {
    Run(
        id: .scheduled(for: minute), jobID: jobID, trigger: .scheduled(for: minute), startedAt: minute,
        ending: .init(at: minute.addingTimeInterval(60), outcome: .blocked(gitHubLogin)),
        agent: .claude
    )
}

@Test func addWritesTheJobWithDefaultsAndPrivateModes() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add(at: utc("2026-12-08T09:00:00.750Z"))
        let job = try fixture.store.loadJob(jobID)
        #expect(job.enabled)
        #expect(job.armedAt == addedAt)
        #expect(job.settings == fixture.settings())
        #expect(job.settings.agent == .claude)
        #expect((job.settings.timeoutMinutes, job.settings.catchUpMinutes, job.settings.historyDays) == (60, 720, 30))
        #expect(job.settings.logDays == 7)
        #expect(try fixture.store.loadPrompt(jobID) == "Summarize yesterday.")
        #expect(try fixture.store.jobIDs() == [jobID])
        for folder in ["", "jobs", "jobs/daily-report"] { #expect(try fixture.mode(folder) == 0o700) }
        for file in ["jobs/daily-report/job.json", "jobs/daily-report/prompt.md"] { #expect(try fixture.mode(file) == 0o600) }
        #expect(try fixture.status(at: addedAt) == .idle(last: nil, nextFire: utc("2026-12-08T10:00:00Z")))
    }
}

@Test func addRefusesWhatNoRunCouldUse() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        #expect(throws: JugiError.jobExists(jobID)) { try fixture.add() }

        let other = try JobID("other")
        func add(_ change: (inout JobSettings) -> Void, prompt: String = "Do it.") throws {
            var settings = fixture.settings()
            change(&settings)
            _ = try fixture.store.addJob(other, settings: settings, prompt: prompt, now: addedAt, calendar: utcCalendar)
        }
        #expect(throws: JugiError.emptyPrompt) { try add({ _ in }, prompt: " \n") }
        #expect(throws: JugiError.scheduleNeverFires("0 0 30 2 *")) { try add { $0.schedule = try! CronSchedule("0 0 30 2 *") } }
        for (field, change) in [
            ("cwd", { (settings: inout JobSettings) in settings.cwd = fixture.folder.appending(component: "missing").path }),
            ("cwd", { $0.cwd = "relative/path" }),
            ("env", { $0.env = ["1PASSWORD": "x"] }),
            ("timeoutMinutes", { $0.timeoutMinutes = 0 }),
            ("catchUpMinutes", { $0.catchUpMinutes = -5 }),
            ("historyDays", { $0.historyDays = 0 }),
            ("logDays", { $0.logDays = 0 }),
        ] as [(String, (inout JobSettings) -> Void)] {
            let error = #expect(throws: JugiError.self) { try add(change) }
            guard case .invalidSetting(let failedField, _) = error else {
                Issue.record("expected an invalid \(field), got \(String(describing: error))")
                continue
            }
            #expect(failedField == field)
        }
        #expect(try fixture.store.jobIDs() == [jobID])
    }
}

/// A command job runs no agent, so it refuses the settings that only an agent reads, and an empty command.
@Test func aCommandJobRefusesWhatOnlyAnAgentReadsAndAnEmptyCommand() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        func add(_ change: (inout JobSettings) -> Void, command: String = "./report.sh") throws {
            var settings = fixture.settings()
            settings.agent = .command
            change(&settings)
            _ = try fixture.store.addJob(jobID, settings: settings, prompt: command, now: addedAt, calendar: utcCalendar)
        }
        #expect(throws: JugiError.emptyCommand) { try add({ _ in }, command: " \n") }
        for (field, words, change) in [
            ("model", "model", { (settings: inout JobSettings) in settings.model = "haiku" }),
            ("effort", "effort", { $0.effort = "low" }),
            ("permission", "permission mode", { $0.permission = "plan" }),
            ("extraArgs", "extra arguments", { $0.extraArgs = ["--verbose"] }),
        ] as [(String, String, (inout JobSettings) -> Void)] {
            #expect(throws: JugiError.invalidSetting(field: field, problem: "A command job runs no agent, so it takes no \(words).")) {
                try add(change)
            }
        }
        #expect(try fixture.store.jobIDs() == [])

        try add { $0.model = " " }
        #expect(try fixture.store.loadJob(jobID).settings.model == nil, "a blank model is no model")
        #expect(try fixture.store.loadPrompt(jobID) == "./report.sh")
    }
}

/// The prompt of an agent never runs as a shell command, and a command never goes to an agent as its prompt.
@Test func editKeepsWhetherAJobRunsACommandOrAnAgent() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let command = try JobID("cost-report")
        var settings = fixture.settings()
        settings.agent = .command
        _ = try fixture.store.addJob(command, settings: settings, prompt: "./report.sh", now: addedAt, calendar: utcCalendar)

        #expect(throws: JugiError.invalidSetting(
            field: "agent",
            problem: "daily-report runs claude, and a job keeps its kind. To run a command, remove it with jugi rm daily-report and add it again."
        )) {
            try fixture.store.editJob(jobID, prompt: "./report.sh", now: addedAt, calendar: utcCalendar) { $0.agent = .command }
        }
        #expect(throws: JugiError.invalidSetting(
            field: "agent",
            problem: "cost-report runs a command, and a job keeps its kind. To run codex, remove it with jugi rm cost-report and add it again."
        )) {
            try fixture.store.editJob(command, prompt: "Summarize yesterday.", now: addedAt, calendar: utcCalendar) { $0.agent = .codex }
        }
        #expect(throws: JugiError.emptyCommand) { try fixture.store.editJob(command, prompt: " ", now: addedAt, calendar: utcCalendar) { _ in } }
        #expect(try fixture.store.loadPrompt(jobID) == "Summarize yesterday.")
        #expect(try fixture.store.loadPrompt(command) == "./report.sh")

        _ = try fixture.store.editJob(jobID, now: addedAt, calendar: utcCalendar) { $0.agent = .codex }
        _ = try fixture.store.editJob(command, prompt: "./report.sh --daily", now: addedAt, calendar: utcCalendar) { _ in }
        #expect(try fixture.store.loadJob(jobID).settings.agent == .codex)
        #expect(try fixture.store.loadJob(command).settings.agent == .command)
        #expect(try fixture.store.loadPrompt(command) == "./report.sh --daily")
    }
}

@Test func ofTwoAddsOfOneIDAtOnceTheJobOnDiskIsEntirelyTheWinners() throws {
    try withTemporaryFolder { folder in
        for round in 0..<40 {
            let store = Store(home: folder.appending(component: "home-\(round)", directoryHint: .isDirectory))
            let added = OSAllocatedUnfairLock(initialState: [String]())
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                let name = index == 0 ? "A" : "B"
                let settings = JobSettings(name: name, schedule: .hourly, cwd: folder.path)
                if (try? store.addJob(jobID, settings: settings, prompt: "Prompt \(name).", now: addedAt, calendar: utcCalendar)) != nil {
                    added.withLock { $0.append(name) }
                }
            }
            let winners = added.withLock { $0 }
            try #require(winners.count == 1, "round \(round): \(winners)")
            #expect(try store.loadJob(jobID).settings.name == winners[0])
            #expect(try store.loadPrompt(jobID) == "Prompt \(winners[0]).", "round \(round)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: store.home.appending(path: "jobs").path) == [jobID.rawValue])
        }
    }
}

@Test func addNamesAJobAfterItsIDWhenTheNameIsEmptyAndEditRefusesAnEmptyName() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        for (id, name) in [("no-name", ""), ("blank-name", " \n")] {
            let id = try JobID(id)
            let settings = JobSettings(name: name, schedule: .hourly, cwd: folder.path)
            let job = try fixture.store.addJob(id, settings: settings, prompt: "Report.", now: addedAt, calendar: utcCalendar)
            #expect(job.settings.name == id.rawValue)
            #expect(try fixture.store.loadJob(id).settings.name == id.rawValue)
        }
        let error = #expect(throws: JugiError.self) {
            try fixture.store.editJob(try JobID("no-name"), now: addedAt, calendar: utcCalendar) { $0.name = " " }
        }
        guard case .invalidSetting("name", _) = error else {
            Issue.record("expected an invalid name, got \(String(describing: error))")
            return
        }
    }
}

@Test func aWorkingFolderIsWrittenStandardizedAndRelativeToTheGivenFolder() {
    #expect(JobSettings.workingFolder("/private/tmp/", relativeTo: nil) == "/tmp")
    #expect(JobSettings.workingFolder("/tmp/./a/../b", relativeTo: nil) == "/tmp/b")
    #expect(JobSettings.workingFolder("b", relativeTo: URL(filePath: "/tmp", directoryHint: .isDirectory)) == "/tmp/b")
    #expect(JobSettings.workingFolder("b", relativeTo: nil) == "b")
    #expect(JobSettings.workingFolder("~/b", relativeTo: nil) == FileManager.default.homeDirectoryForCurrentUser.appending(path: "b").path)
    #expect(JobSettings.workingFolder("/tmp/ b ", relativeTo: nil) == "/tmp/ b ")
}

@Test func aWorkingFolderThatIsAFileIsCalledAFile() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        let file = folder.appending(component: "notes.txt")
        try write("", to: file)
        var settings = fixture.settings()
        settings.cwd = file.path
        let error = #expect(throws: JugiError.self) {
            try fixture.store.addJob(jobID, settings: settings, prompt: "Report.", now: addedAt, calendar: utcCalendar)
        }
        #expect(error == .invalidSetting(field: "cwd", problem: "\(file.path) is a file, not a folder. Choose the folder the job runs in."))
    }
}

@Test func surroundingSpacesAreTrimmedFromTheNameModelEffortAndPermission() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        var settings = fixture.settings()
        settings.name = " Daily report\n"
        settings.model = "  sonnet \n"
        settings.effort = " high"
        settings.permission = "\tplan "
        settings.extraArgs = [" --verbose "]
        let added = try fixture.store.addJob(jobID, settings: settings, prompt: "Report.", now: addedAt, calendar: utcCalendar)
        for job in [added, try fixture.store.loadJob(jobID)] {
            #expect(job.settings.name == "Daily report")
            #expect(job.settings.model == "sonnet")
            #expect(job.settings.effort == "high")
            #expect(job.settings.permission == "plan")
            #expect(job.settings.extraArgs == [" --verbose "])
        }
        _ = try fixture.store.editJob(jobID, now: addedAt, calendar: utcCalendar) { $0.model = " opus " }
        #expect(try fixture.store.loadJob(jobID).settings.model == "opus")
    }
}

@Test func unsetEnvRemovesAVariableAndRefusesOneTheJobDoesNotHave() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        var settings = fixture.settings()
        settings.env = ["GH_TOKEN": "secret-value", "LANG": "C"]
        _ = try fixture.store.addJob(jobID, settings: settings, prompt: "Report.", now: addedAt, calendar: utcCalendar)

        let job = try fixture.store.editJob(jobID, now: addedAt, calendar: utcCalendar) { try $0.unsetEnv("LANG") }
        #expect(job.settings.env == ["GH_TOKEN": "secret-value"])

        let error = #expect(throws: JugiError.self) {
            try fixture.store.editJob(jobID, now: addedAt, calendar: utcCalendar) { try $0.unsetEnv("GH_TOKN") }
        }
        guard case .invalidSetting("env", let problem) = error else {
            Issue.record("expected an invalid env, got \(String(describing: error))")
            return
        }
        #expect(problem.contains("GH_TOKEN"))
        #expect(!problem.contains("secret-value"))
        #expect(try fixture.store.loadJob(jobID).settings.env == ["GH_TOKEN": "secret-value"])
    }
}

@Test func editChangesOnlyWhatItIsGivenAndAScheduleChangeMovesArmedAt() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let later = utc("2026-12-08T12:00:00Z")

        var job = try fixture.store.editJob(jobID, now: later, calendar: utcCalendar) { $0.model = "sonnet" }
        #expect(job.settings.model == "sonnet")
        #expect(job.armedAt == addedAt)
        #expect(job.settings.schedule.expression == "0 10 * * *")

        job = try fixture.store.editJob(jobID, now: later, calendar: utcCalendar) { $0.schedule = try CronSchedule("0  10 * * *") }
        #expect(job.armedAt == addedAt)

        job = try fixture.store.editJob(jobID, prompt: "New prompt.", now: later, calendar: utcCalendar) { $0.schedule = .hourly; $0.model = "" }
        #expect(job.armedAt == later)
        #expect(job.settings.model == nil)
        #expect(try fixture.store.loadJob(jobID) == job)
        #expect(try fixture.store.loadPrompt(jobID) == "New prompt.")

        let missing = try JobID("missing")
        #expect(throws: JugiError.jobNotFound(missing)) {
            try fixture.store.editJob(missing, now: later, calendar: utcCalendar) { _ in }
        }
    }
}

@Test func aScheduleWrittenDifferentlyThatFiresAtTheSameTimesDoesNotMoveArmedAt() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let blocked = blockedRun(at: utc("2026-12-08T10:00:00Z"))
        try fixture.writeRun(blocked)
        let later = utc("2026-12-08T12:00:00Z")

        for expression in ["00 10 * * *", "0 10 * * 0-7", "0 10 1-31 * 0-6"] {
            let job = try fixture.store.editJob(jobID, now: later, calendar: utcCalendar) { $0.schedule = try CronSchedule(expression) }
            #expect(job.armedAt == addedAt, "\(expression)")
            #expect(job.settings.schedule.expression == expression)
            guard case .needsAttention(blocked.id, _, _) = try fixture.status(at: later) else {
                Issue.record("\(expression) cleared the blocked run")
                return
            }
        }

        let job = try fixture.store.editJob(jobID, now: later, calendar: utcCalendar) { $0.schedule = try CronSchedule("0 10 * * 1-5") }
        #expect(job.armedAt == later)
        let last = LastRun(runID: blocked.id, outcome: .blocked(gitHubLogin), endedAt: utc("2026-12-08T10:01:00Z"))
        #expect(try fixture.status(at: later) == .idle(last: last, nextFire: utc("2026-12-09T10:00:00Z")))
    }
}

/// A pause, like a resume, moves `armedAt` to now, so a block from before it stops counting but stays the last run.
@Test func aPauseClearsABlockFromBeforeItAndTheBlockStaysTheLastRun() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let blocked = blockedRun(at: utc("2026-12-08T10:00:00Z"))
        try fixture.writeRun(blocked)
        let afterRun = utc("2026-12-08T11:00:00.750Z")
        guard case .needsAttention(blocked.id, _, _) = try fixture.status(at: afterRun) else {
            Issue.record("expected the blocked run to need attention")
            return
        }
        let last = LastRun(runID: blocked.id, outcome: .blocked(gitHubLogin), endedAt: utc("2026-12-08T10:01:00Z"))

        let paused = try fixture.store.pauseJob(jobID, now: afterRun)
        #expect(paused.enabled == false)
        #expect(paused.armedAt == utc("2026-12-08T11:00:00Z"))
        #expect(try fixture.store.loadJob(jobID) == paused)
        #expect(try fixture.status(at: afterRun) == .paused(last: last))

        let later = utc("2026-12-08T12:00:00Z")
        let resumed = try fixture.store.resumeJob(jobID, now: later)
        #expect(resumed.enabled)
        #expect(resumed.armedAt == later)
        #expect(try fixture.status(at: later) == .idle(last: last, nextFire: utc("2026-12-09T10:00:00Z")))
    }
}

/// A person paused a job, started a run of it by hand, and a login blocked the run. The job needs attention while it
/// stays paused. A resume clears the block, which stays the last run, and the next run that ends blocked needs
/// attention again.
@Test func aBlockedRunOfAPausedJobNeedsAttentionUntilAResumeAndTheNextBlockNeedsItAgain() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add(at: utc("2026-12-10T09:00:00Z"))
        func manualRun(from start: String, to end: String) -> Run {
            Run(
                id: .manual(startedAt: utc(start)), jobID: jobID, trigger: .manual, startedAt: utc(start),
                ending: .init(at: utc(end), outcome: .blocked(gitHubLogin)), agent: .claude
            )
        }
        _ = try fixture.store.pauseJob(jobID, now: utc("2026-12-11T00:30:00Z"))

        let first = manualRun(from: "2026-12-11T00:32:26Z", to: "2026-12-11T00:32:47Z")
        try fixture.writeRun(first)
        let firstEnded = utc("2026-12-11T00:32:47Z")
        #expect(try fixture.status(at: utc("2026-12-11T00:32:50Z")) == .needsAttention(runID: first.id, block: gitHubLogin, endedAt: firstEnded))
        let paused = try fixture.store.loadJob(jobID)
        #expect(!paused.enabled)
        #expect(try fixture.store.fireDecision(for: paused, now: utc("2026-12-11T10:00:30Z"), calendar: utcCalendar) == .paused)

        let resumedAt = utc("2026-12-11T00:32:58Z")
        _ = try fixture.store.resumeJob(jobID, now: resumedAt)
        let last = LastRun(runID: first.id, outcome: .blocked(gitHubLogin), endedAt: firstEnded)
        #expect(try fixture.status(at: resumedAt) == .idle(last: last, nextFire: utc("2026-12-11T10:00:00Z")))

        let second = manualRun(from: "2026-12-11T00:33:04Z", to: "2026-12-11T00:33:21Z")
        try fixture.writeRun(second)
        let secondEnded = utc("2026-12-11T00:33:21Z")
        #expect(try fixture.status(at: utc("2026-12-11T00:33:30Z")) == .needsAttention(runID: second.id, block: gitHubLogin, endedAt: secondEnded))
    }
}

@Test func removeDeletesTheJobAndItsRuns() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        try fixture.writeRun(blockedRun(at: utc("2026-12-08T10:00:00Z")))
        try fixture.store.removeJob(jobID)
        #expect(try fixture.store.jobIDs() == [])
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appending(path: "runs/daily-report").path))
        #expect(throws: JugiError.jobNotFound(jobID)) { try fixture.store.removeJob(jobID) }
    }
}

@Test func removeDeletesTheDefinitionFirstAndTheLockFileLast() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let run = blockedRun(at: utc("2026-12-08T10:00:00Z"))
        try fixture.writeRun(run)
        // A record that cannot be deleted stops rm halfway, so what is already gone shows the order.
        let stuck = fixture.home.appending(path: "runs/daily-report/\(run.id)/run.json")
        try #require(chflags(stuck.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(stuck.path, 0) }

        let error = #expect(throws: JugiError.self) { try fixture.store.removeJob(jobID) }
        guard case .fileSystem(stuck.path, _) = error else {
            Issue.record("expected an error that names \(stuck.path), got \(String(describing: error))")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appending(path: "jobs/daily-report/job.json").path))
        #expect(FileManager.default.fileExists(atPath: fixture.store.lock(of: jobID).url.path))

        try #require(chflags(stuck.path, 0) == 0)
        try fixture.store.removeJob(jobID)
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appending(path: "jobs/daily-report").path))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appending(path: "runs/daily-report").path))
    }
}

@Test func aRunStartingDuringRemoveFindsTheLockHeldAndRemoveDeletesWhatItLeft() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let runs = fixture.home.appending(path: "runs/daily-report", directoryHint: .isDirectory)
        // Enough claims that rm is still deleting them when the run below starts.
        for index in 0..<2000 {
            #expect(try fixture.store.claimRun(try #require(RunID("20261101T000000Z-\(index)")), of: jobID) == .claimed)
        }
        try #require(try fixture.store.lock(of: jobID).tryAcquire()).release()
        // The run stops after it finds the lock held, and leaves its claim behind.
        let starter = try OtherProcess.startingARunWhenFolderChanges(runs, claiming: "20261208T100000Z-s")
        defer { starter.stop() }

        try fixture.store.removeJob(jobID)
        #expect(starter.readLine() == "busy")
        #expect(try fixture.store.jobIDs() == [])
        #expect(!FileManager.default.fileExists(atPath: runs.path))
    }
}

@Test func claimingTheSameRunTwiceIsACollisionNotAnError() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let fire = RunID.scheduled(for: utc("2026-12-08T10:00:00Z"))
        #expect(try fixture.store.claimRun(fire, of: jobID) == .claimed)
        #expect(try fixture.store.claimRun(fire, of: jobID) == .alreadyClaimed)
        #expect(try fixture.store.claimRun(.scheduled(for: utc("2026-12-09T10:00:00Z")), of: jobID) == .claimed)
        #expect(try fixture.mode("runs/daily-report/\(fire)") == 0o700)
    }
}

@Test func aClaimThatNeverStartedIsListedButDoesNotDecideStatus() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let blocked = blockedRun(at: utc("2026-12-08T10:00:00Z"))
        try fixture.writeRun(blocked)
        let claim = RunID.scheduled(for: utc("2026-12-08T11:00:00Z"))
        #expect(try fixture.store.claimRun(claim, of: jobID) == .claimed)

        #expect(try fixture.store.runIDs(of: jobID) == [blocked.id, claim])
        #expect(try fixture.store.loadRun(claim, of: jobID) == nil)
        #expect(try fixture.store.loadRun(blocked.id, of: jobID) == blocked)
        #expect(try fixture.status(at: utc("2026-12-08T11:30:00Z")) == .needsAttention(runID: blocked.id, block: gitHubLogin, endedAt: blocked.endedAt!))
    }
}

@Test func statusReadsOnlyTheNewestRunsItNeeds() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let old = RunID.scheduled(for: utc("2026-12-08T10:00:00Z"))
        #expect(try fixture.store.claimRun(old, of: jobID) == .claimed)
        try write("not json", to: fixture.home.appending(path: "runs/daily-report/\(old)/run.json"))
        let newer = Run(
            id: .scheduled(for: utc("2026-12-08T11:00:00Z")), jobID: jobID, trigger: .scheduled(for: utc("2026-12-08T11:00:00Z")),
            startedAt: utc("2026-12-08T11:00:00Z"), ending: .init(at: utc("2026-12-08T11:05:00Z"), outcome: .succeeded(summary: "Done.")),
            agent: .claude
        )
        try fixture.writeRun(newer)

        let status = try fixture.status(at: utc("2026-12-08T12:00:00Z"))
        #expect(status == .idle(last: LastRun(runID: newer.id, outcome: .succeeded(summary: "Done."), endedAt: utc("2026-12-08T11:05:00Z")),
                                nextFire: utc("2026-12-09T10:00:00Z")))

        try write("not json", to: fixture.home.appending(path: "runs/daily-report/\(newer.id)/run.json"))
        let error = #expect(throws: JugiError.self) { try fixture.status(at: utc("2026-12-08T12:00:00Z")) }
        guard case .invalidFile(let path, _) = error else {
            Issue.record("expected an invalid file, got \(String(describing: error))")
            return
        }
        #expect(path.hasSuffix("runs/daily-report/\(newer.id)/run.json"))
    }
}

@Test func aFileFromANewerJugiIsRejectedByName() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let run = blockedRun(at: utc("2026-12-08T10:00:00Z"))
        try fixture.writeRun(run)
        let jobFile = fixture.home.appending(path: "jobs/daily-report/job.json")
        let runFile = fixture.home.appending(path: "runs/daily-report/\(run.id)/run.json")
        for file in [jobFile, runFile] {
            let text = try String(contentsOf: file, encoding: .utf8)
            try text.replacingOccurrences(of: #""schemaVersion": 1"#, with: #""schemaVersion": 2"#).write(to: file, atomically: true, encoding: .utf8)
        }
        #expect(throws: JugiError.newerFile(path: jobFile.path, schemaVersion: 2)) { try fixture.store.loadJob(jobID) }
        #expect(throws: JugiError.newerFile(path: runFile.path, schemaVersion: 2)) { try fixture.store.loadRun(run.id, of: jobID) }
    }
}

@Test func aJobFolderWithoutJobJSONIsNotListed() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        try write("Report.", to: fixture.home.appending(path: "jobs/no-definition/prompt.md"))
        #expect(try fixture.store.jobIDs() == [jobID])
    }
}

@Test func armedAtFromAddAndResumeIsAWholeSecond() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        let added = try fixture.store.addJob(
            jobID, settings: fixture.settings(), prompt: "Report.", now: addedAt.addingTimeInterval(0.75), calendar: utcCalendar
        )
        #expect(added.armedAt == addedAt)
        let later = utc("2026-12-08T12:00:00Z")
        #expect(try fixture.store.resumeJob(jobID, now: later.addingTimeInterval(0.5)).armedAt == later)
    }
}

@Test func aMissingKeyIsNamed() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let jobFile = fixture.home.appending(path: "jobs/daily-report/job.json")
        let text = try String(contentsOf: jobFile, encoding: .utf8)
        try text.replacingOccurrences(of: "  \"precheck\": null,\n", with: "").write(to: jobFile, atomically: true, encoding: .utf8)
        let error = #expect(throws: JugiError.self) { try fixture.store.loadJob(jobID) }
        guard case .invalidFile(jobFile.path, let problem) = error else {
            Issue.record("expected an invalid file, got \(String(describing: error))")
            return
        }
        #expect(problem.contains("'precheck'"))
    }
}

@Test(arguments: [Double.nan, .infinity, -.infinity])
func aCostThatIsNotAFiniteNumberIsWrittenAsNull(cost: Double) throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        var run = blockedRun(at: utc("2026-12-08T10:00:00Z"))
        run.costUSD = cost
        try fixture.writeRun(run)
        run.costUSD = nil
        #expect(try fixture.store.loadRun(run.id, of: jobID) == run)
    }
}

@Test func aRunWhoseFileWouldNotReadBackIsNotWritten() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        // The ISO 8601 form cannot hold a start this far in the past, so its text would not parse.
        let run = Run(
            id: .manual(startedAt: utc("2026-12-08T10:00:00Z")), jobID: jobID, trigger: .manual,
            startedAt: Date(timeIntervalSince1970: -1e12), agent: .claude
        )
        #expect(try fixture.store.claimRun(run.id, of: jobID) == .claimed)
        let error = #expect(throws: JugiError.self) { try fixture.store.saveRun(run) }
        guard case .refusedToWrite(let path, let problem) = error else {
            Issue.record("expected a refused write, got \(String(describing: error))")
            return
        }
        #expect(path == fixture.home.appending(path: "runs/daily-report/\(run.id)/run.json").path)
        #expect(problem.hasPrefix("'startedAt'"))
        #expect(try fixture.store.loadRun(run.id, of: jobID) == nil)
    }
}

@Test func aNumberThatDoesNotFitItsFieldIsNamedWithWhatItShouldBe() throws {
    try withTemporaryFolder { folder in
        let fixture = Fixture(folder: folder)
        try fixture.add()
        let started = utc("2026-12-08T10:00:00Z")
        let run = Run(
            id: .scheduled(for: started), jobID: jobID, trigger: .scheduled(for: started), startedAt: started,
            ending: .init(at: started.addingTimeInterval(60), outcome: .failed(exitCode: 2, message: "crashed")),
            pid: 4242, agent: .claude, costUSD: 0.25
        )
        try fixture.writeRun(run)
        let jobFile = fixture.home.appending(path: "jobs/daily-report/job.json")
        let runFile = fixture.home.appending(path: "runs/daily-report/\(run.id)/run.json")
        let original = try [jobFile, runFile].map { try String(contentsOf: $0, encoding: .utf8) }

        func problem(in file: URL, replacing old: String, with new: String) throws -> String? {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(text.contains(old))
            try text.replacingOccurrences(of: old, with: new).write(to: file, atomically: true, encoding: .utf8)
            defer { try? original[file == jobFile ? 0 : 1].write(to: file, atomically: true, encoding: .utf8) }
            do {
                if file == jobFile { _ = try fixture.store.loadJob(jobID) } else { _ = try fixture.store.loadRun(run.id, of: jobID) }
                return nil
            } catch JugiError.invalidFile(file.path, let problem) {
                return problem
            }
        }

        // A number too large or too small for any integer is answered with the field's own rule, as one that fits is.
        for (field, value) in [("timeoutMinutes", 60), ("catchUpMinutes", 720), ("historyDays", 30), ("logDays", 7)] {
            let old = "\"\(field)\": \(value)"
            let rule = "'\(field)': The number is out of range. Use a whole number from 1 to \(Int.max)."
            #expect(try problem(in: jobFile, replacing: old, with: "\"\(field)\": 99999999999999999999") == rule)
            #expect(try problem(in: jobFile, replacing: old, with: "\"\(field)\": -99999999999999999999") == rule)
            #expect(try problem(in: jobFile, replacing: old, with: "\"\(field)\": 0") == "\(field) must be at least 1, but it is 0.")
            #expect(try problem(in: jobFile, replacing: old, with: "\"\(field)\": 1.5") == "'\(field)' should be a whole number.")
        }
        for file in [jobFile, runFile] {
            #expect(try problem(in: file, replacing: #""schemaVersion": 1"#, with: #""schemaVersion": 99999999999999999999"#)
                == "'schemaVersion': The number is out of range. Use 1.")
            #expect(try problem(in: file, replacing: #""schemaVersion": 1"#, with: #""schemaVersion": 0"#) == "schemaVersion 0 is not a version. Use 1.")
            #expect(try problem(in: file, replacing: #""schemaVersion": 1"#, with: #""schemaVersion": 1.5"#) == "'schemaVersion' should be a whole number.")
        }
        let whole32 = "a whole number from \(Int32.min) to \(Int32.max)."
        #expect(try problem(in: runFile, replacing: #""pid": 4242"#, with: #""pid": 1.5"#) == "'pid' should be a whole number.")
        #expect(try problem(in: runFile, replacing: #""exitCode": 2"#, with: #""exitCode": 4294967296"#)
            == "'outcome.exitCode': The number is out of range. Use \(whole32)")
        #expect(try problem(in: runFile, replacing: #""costUSD": 0.25"#, with: #""costUSD": 1e400"#)?.hasPrefix("'costUSD': The number is out of range.") == true)
    }
}

@Test func theHomeIsJugiHomeOrDotJugi() {
    let user = URL(fileURLWithPath: "/example/home", isDirectory: true)
    let here = URL(fileURLWithPath: "/work/here", isDirectory: true)
    #expect(Store.home(environment: [:], userHome: user, currentDirectory: here).path == "/example/home/.jugi")
    #expect(Store.home(environment: ["JUGI_HOME": ""], userHome: user, currentDirectory: here).path == "/example/home/.jugi")
    #expect(Store.home(environment: ["JUGI_HOME": "/srv/jugi"], userHome: user, currentDirectory: here).path == "/srv/jugi")
    #expect(Store.home(environment: ["JUGI_HOME": "state/../jugi"], userHome: user, currentDirectory: here).path == "/work/here/jugi")
}
