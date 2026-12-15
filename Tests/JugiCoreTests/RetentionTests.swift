import Foundation
@testable import JugiCore
import Testing

private let jobID = try! JobID("daily-report")
private let now = utc("2026-12-08T12:00:00Z")
private let gitHubLogin = Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login")

private func scheduled(_ fire: String, _ outcome: Outcome? = .succeeded(summary: "Posted the report.")) -> Run {
    let fireTime = utc(fire)
    return Run(
        id: .scheduled(for: fireTime), jobID: jobID, trigger: .scheduled(for: fireTime), startedAt: fireTime.addingTimeInterval(4),
        ending: outcome.map { Run.Ending(at: fireTime.addingTimeInterval(64), outcome: $0) }, agent: .claude
    )
}

private func manual(_ started: String, _ outcome: Outcome? = .succeeded(summary: "Posted the report.")) -> Run {
    let start = utc(started)
    return Run(
        id: RunID(String(RunID.scheduled(for: start).rawValue.dropLast()) + "m")!, jobID: jobID, trigger: .manual,
        startedAt: start, ending: outcome.map { Run.Ending(at: start.addingTimeInterval(60), outcome: $0) }, agent: .claude
    )
}

private struct Home {
    let folder: URL
    var store: Store { Store(home: folder.appending(component: "home", directoryHint: .isDirectory)) }

    init(_ folder: URL, historyDays: Int, catchUpMinutes: Int = 60, logDays: Int = 7) throws {
        self.folder = folder
        var settings = JobSettings(name: "Daily report", schedule: try CronSchedule("0 10 * * *"), cwd: folder.path)
        settings.historyDays = historyDays
        settings.catchUpMinutes = catchUpMinutes
        settings.logDays = logDays
        _ = try store.addJob(jobID, settings: settings, prompt: "Summarize yesterday.", now: utc("2026-10-01T00:00:00Z"), calendar: utcCalendar)
    }

    func add(_ runs: Run...) throws {
        for run in runs {
            #expect(try store.claimRun(run.id, of: jobID) == .claimed)
            try store.saveRun(run)
        }
    }

    func expiredRuns() throws -> [RunID] {
        try store.expiredRuns(of: store.loadJob(jobID), now: now, calendar: utcCalendar)
    }

    func runsWithExpiredLogs() throws -> [RunID] {
        try store.runsWithExpiredLogs(of: store.loadJob(jobID), now: now, calendar: utcCalendar)
    }

    /// Deletes what retention lists, the way the scheduler will.
    func deleteExpiredRuns() throws {
        for run in try expiredRuns() { try FileManager.default.removeItem(at: store.home.appending(path: "runs/daily-report/\(run)")) }
    }

    func status() throws -> JobStatus {
        try store.status(of: store.loadJob(jobID), now: now, calendar: utcCalendar)
    }

    /// A file or folder named the way the store names a write in progress to `relativePath`.
    func leftover(of relativePath: String, folder: Bool = false, modified: Date) throws -> URL {
        let url = Files.temporaryName(for: store.home.appending(path: relativePath))
        try entry(url, folder: folder, modified: modified)
        return url
    }

    func entry(_ url: URL, folder: Bool = false, modified: Date) throws {
        try write("left over", to: folder ? url.appending(component: "job.json") : url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}

@Test func runsOlderThanHistoryDaysExpireOldestFirst() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 3)
        let runs = (1...8).map { scheduled(String(format: "2026-12-%02dT10:00:00Z", $0)) }
        for run in runs { try home.add(run) }
        #expect(try home.expiredRuns() == runs[0..<5].map(\.id))
    }
}

@Test func aRunExpiresOnlyOnceItIsMoreThanHistoryDaysOld() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 1)
        let older = manual("2026-12-07T11:59:59Z")
        try home.add(older, manual("2026-12-07T12:00:00Z"), scheduled("2026-12-08T10:00:00Z"))
        #expect(try home.expiredRuns() == [older.id])
    }
}

/// The last run that the status shows never expires, also once a pause has made it stop counting.
@Test func theLastRunNeverExpiresEvenWithSkippedRunsAfterIt() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 3)
        let blocked = scheduled("2026-11-01T10:00:00Z", .blocked(gitHubLogin))
        let skipped = (2...4).map { scheduled(String(format: "2026-11-%02dT10:00:00Z", $0), .skipped(.overlap)) }
        try home.add(blocked)
        for run in skipped { try home.add(run) }

        #expect(try home.expiredRuns() == skipped.map(\.id))
        try home.deleteExpiredRuns()
        #expect(try home.status() == .needsAttention(runID: blocked.id, block: gitHubLogin, endedAt: blocked.endedAt!))

        _ = try home.store.pauseJob(jobID, now: now)
        #expect(try home.status() == .paused(last: LastRun(runID: blocked.id, outcome: .blocked(gitHubLogin), endedAt: blocked.endedAt!)))
        #expect(try home.expiredRuns() == [])
        #expect(try home.store.runIDs(of: jobID) == [blocked.id])
    }
}

@Test func aRunThatIsGoingNeverExpiresAndNeitherDoesTheCountedRunBeforeIt() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 1)
        let oldest = scheduled("2026-12-01T10:00:00Z")
        let blocked = scheduled("2026-12-02T10:00:00Z", .blocked(gitHubLogin))
        let going = manual("2026-12-03T09:00:00Z", nil)
        try home.add(oldest, blocked, going)

        let lock = try #require(try home.store.lock(of: jobID).tryAcquire())
        #expect(try home.expiredRuns() == [oldest.id])
        lock.release()
        // With the lock free, that run stopped without an outcome, so it is the newest counted run and the block no longer is.
        #expect(try home.expiredRuns() == [oldest.id, blocked.id])
    }
}

@Test func aFireTimeTheSchedulerMayStillCatchUpDoesNotExpire() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 1, catchUpMinutes: 2880)
        let beyondCatchUp = RunID.scheduled(for: utc("2026-12-06T11:00:00Z"))
        let withinCatchUp = RunID.scheduled(for: utc("2026-12-06T13:00:00Z"))
        for id in [beyondCatchUp, withinCatchUp] { #expect(try home.store.claimRun(id, of: jobID) == .claimed) }
        #expect(try home.expiredRuns() == [beyondCatchUp])
    }
}

@Test func aJobWithNoRunsOrOnlySkippedRunsGetsASensibleAnswer() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 1)
        #expect(try home.expiredRuns() == [])
        let skipped = (1...3).map { scheduled(String(format: "2026-12-%02dT10:00:00Z", $0), .skipped(.overlap)) }
        for run in skipped { try home.add(run) }
        #expect(try home.expiredRuns() == skipped.map(\.id))
    }
}

@Test func thousandsOfOldRunsAllExpireExceptTheNewestCountedOne() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 1)
        let claims = (0..<3000).map { RunID.scheduled(for: utc("2026-12-01T00:00:00Z").addingTimeInterval(Double($0) * 60)) }
        for id in claims { #expect(try home.store.claimRun(id, of: jobID) == .claimed) }
        let counted = scheduled("2026-12-04T10:00:00Z")
        try home.add(counted)
        #expect(try home.expiredRuns() == claims)
    }
}

@Test func theLogsOfRunsOlderThanLogDaysExpireOldestFirstWhileTheirRecordsStay() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, logDays: 2)
        let runs = (1...8).map { scheduled(String(format: "2026-12-%02dT10:00:00Z", $0)) }
        for run in runs { try home.add(run) }
        #expect(try home.runsWithExpiredLogs() == runs[0..<6].map(\.id))
        #expect(try home.expiredRuns() == [])

        let older = manual("2026-12-06T11:59:59Z")
        try home.add(older, manual("2026-12-06T12:00:00Z"))
        #expect(try home.runsWithExpiredLogs() == runs[0..<6].map(\.id) + [older.id], "a run is more than 2 days old only after 2 days")
    }
}

/// The run of a fire time that the scheduler may still catch up may start in the tick of the day's pass, so its logs
/// stay as long as its claim does, whatever logDays says.
@Test func theLogsOfARunWhoseFireTimeTheSchedulerMayStillCatchUpStay() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, catchUpMinutes: 2880, logDays: 1)
        let beyondCatchUp = scheduled("2026-12-06T11:59:00Z")
        let lastCaughtUp = scheduled("2026-12-06T12:00:00Z")
        let withinCatchUp = scheduled("2026-12-07T10:00:00Z")
        try home.add(beyondCatchUp, lastCaughtUp, withinCatchUp)
        let expired = try home.runsWithExpiredLogs()
        #expect(expired == [beyondCatchUp.id])
    }
}

/// The menu bar app, jugi show, and jugi logs explain a block from the logs of its run, so they stay while the job
/// needs attention, also while it is paused, and age like the others once a resume clears the block.
@Test func theLogsOfTheRunThatTheJobNeedsAttentionForStayUntilTheBlockClears() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, logDays: 2)
        let first = scheduled("2026-11-30T10:00:00Z")
        let blocked = scheduled("2026-12-01T10:00:00Z", .blocked(gitHubLogin))
        let skipped = scheduled("2026-12-02T10:00:00Z", .skipped(.overlap))
        try home.add(first, blocked, skipped)
        #expect(try home.status() == .needsAttention(runID: blocked.id, block: gitHubLogin, endedAt: blocked.endedAt!))
        #expect(try home.runsWithExpiredLogs() == [first.id, skipped.id])

        _ = try home.store.pauseJob(jobID, now: blocked.startedAt)
        #expect(try home.runsWithExpiredLogs() == [first.id, skipped.id], "the job was paused while the blocked run was going")

        _ = try home.store.resumeJob(jobID, now: now)
        #expect(try home.runsWithExpiredLogs() == [first.id, blocked.id, skipped.id])
    }
}

@Test func theLogsOfTheRunThatIsGoingStayAndThoseOfTheBlockBeforeItAge() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, logDays: 1)
        let blocked = scheduled("2026-12-01T10:00:00Z", .blocked(gitHubLogin))
        let going = manual("2026-12-03T09:00:00Z", nil)
        try home.add(blocked, going)

        let lock = try #require(try home.store.lock(of: jobID).tryAcquire())
        #expect(try home.runsWithExpiredLogs() == [blocked.id])
        lock.release()
        // With the lock free, that run stopped without an outcome, and it is the newest counted run.
        #expect(try home.runsWithExpiredLogs() == [blocked.id, going.id])
    }
}

/// A run folder goes after historyDays, and its logs with it, so logDays above historyDays keeps the logs as long as the
/// run folder. The newest counted run outlives historyDays, and its logs go after logDays.
@Test func logDaysAboveHistoryDaysKeepTheLogsAsLongAsTheRunFolder() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 3, logDays: 10)
        let first = scheduled("2026-11-20T10:00:00Z")
        try home.add(first)
        #expect(try home.expiredRuns() == [], "the newest counted run outlives historyDays")
        #expect(try home.runsWithExpiredLogs() == [first.id])

        let second = scheduled("2026-12-01T10:00:00Z")
        try home.add(second)
        #expect(try home.expiredRuns() == [first.id])
        try home.deleteExpiredRuns()
        #expect(try home.runsWithExpiredLogs() == [], "the logs of a run 7 days old stay with its folder")
    }
}

/// Writes every file that a Codex run with a precheck leaves next to `run.json`, the output of a command job's run,
/// and the leftover of a write to `run.json` that stopped.
private func addLogs(of run: Run, to home: Home) throws -> URL {
    let folder = home.store.runFolder(run.id, of: jobID)
    for name in ["command.json", "events.jsonl", "stderr.log", "precheck.log", "output.log", "report-schema.json"] {
        try write("\(name) of \(run.id)\n", to: folder.appending(component: name))
    }
    try write("left over", to: Files.temporaryName(for: folder.appending(component: "run.json")))
    return folder
}

private func names(in folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
}

private func size(of file: URL) throws -> Int {
    try #require(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
}

@Test func deletingTheLogsOfARunKeepsItsRecordAndLeavesAnEmptyMarkForEachLogThatJugiReads() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, logDays: 2)
        let run = scheduled("2026-12-01T10:00:00Z")
        try home.add(run)
        let runFolder = try addLogs(of: run, to: home)
        let record = try Data(contentsOf: runFolder.appending(component: "run.json"))
        for file in RunFile.allCases { #expect(!home.store.logWasDeleted(file, in: run.id, of: jobID)) }

        #expect(try home.runsWithExpiredLogs() == [run.id])
        try home.store.deleteLogs(of: run.id, of: jobID)

        let left = try names(in: runFolder)
        #expect(left == ["command.json.deleted", "events.jsonl.deleted", "logs.deleted", "output.log.deleted", "precheck.log.deleted", "run.json", "stderr.log.deleted"])
        for name in left where name != "run.json" { #expect(try size(of: runFolder.appending(component: name)) == 0) }
        #expect(try Data(contentsOf: runFolder.appending(component: "run.json")) == record)
        for file in RunFile.allCases { #expect(home.store.logWasDeleted(file, in: run.id, of: jobID)) }
        #expect(home.store.agentStarted(in: run.id, of: jobID), "the mark of command.json still says that the agent started")
        #expect(try home.runsWithExpiredLogs() == [], "logs.deleted says that a pass finished the folder")

        try home.store.deleteLogs(of: run.id, of: jobID)
        #expect(try names(in: runFolder) == left, "deleting the logs again changes nothing")
    }
}

@Test func aLogThatTheRunNeverWroteIsNotTakenForADeletedOne() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, logDays: 2)
        let run = scheduled("2026-12-01T10:00:00Z", .blocked(Block(reason: .precheck, on: "./check.sh", detail: "offline")))
        try home.add(run)
        try write("looking\noffline\n", to: home.store.url(of: .precheck, in: run.id, of: jobID))
        #expect(!home.store.agentStarted(in: run.id, of: jobID))

        try home.store.deleteLogs(of: run.id, of: jobID)

        #expect(try names(in: home.store.runFolder(run.id, of: jobID)) == ["logs.deleted", "precheck.log.deleted", "run.json"])
        #expect(home.store.logWasDeleted(.precheck, in: run.id, of: jobID))
        for file in [RunFile.command, .events, .stderr] { #expect(!home.store.logWasDeleted(file, in: run.id, of: jobID)) }
        #expect(!home.store.agentStarted(in: run.id, of: jobID))
    }
}

/// A pass can stop after it left the mark of a log and before it deleted the log. The log is then read as before, and
/// the next pass deletes it.
@Test func aLogWhoseDeletionStoppedAfterItsMarkIsReadAsBeforeAndTheNextPassDeletesIt() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, logDays: 2)
        let run = scheduled("2026-12-01T10:00:00Z")
        try home.add(run)
        let runFolder = try addLogs(of: run, to: home)
        try write("", to: runFolder.appending(component: "events.jsonl.deleted"))

        #expect(!home.store.logWasDeleted(.events, in: run.id, of: jobID))
        #expect(try String(contentsOf: home.store.url(of: .events, in: run.id, of: jobID), encoding: .utf8) == "events.jsonl of \(run.id)\n")
        #expect(try home.runsWithExpiredLogs() == [run.id], "without logs.deleted, the next pass lists the folder again")

        try home.store.deleteLogs(of: run.id, of: jobID)
        #expect(home.store.logWasDeleted(.events, in: run.id, of: jobID))
        #expect(try names(in: runFolder).count == 7)
    }
}

@Test func aDeletionThatFailsLeavesNoLogsDeletedSoTheNextPassListsTheFolderAgain() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, logDays: 2)
        let run = scheduled("2026-12-01T10:00:00Z")
        try home.add(run)
        let runFolder = try addLogs(of: run, to: home)
        let locked = runFolder.appending(component: "notes", directoryHint: .isDirectory)
        try write("kept", to: locked.appending(component: "note.md"))
        chmod(locked.path, 0o500)
        defer { chmod(locked.path, 0o700) }

        #expect(throws: (any Error).self) { try home.store.deleteLogs(of: run.id, of: jobID) }
        #expect(try !names(in: runFolder).contains("logs.deleted"))
        #expect(try home.runsWithExpiredLogs() == [run.id])

        chmod(locked.path, 0o700)
        try home.store.deleteLogs(of: run.id, of: jobID)
        #expect(try names(in: runFolder).contains("logs.deleted"))
        #expect(try home.runsWithExpiredLogs() == [])
    }
}

/// A log goes only once its mark is there. On a full disk, a file can still be deleted but none created, so a pass that
/// cannot leave the mark of a log stops with the log in place, and no reader takes it for a log the run never wrote.
@Test func aPassThatCannotLeaveTheMarkOfALogLeavesTheLogInPlace() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, logDays: 2)
        let run = scheduled("2026-12-01T10:00:00Z")
        try home.add(run)
        try denyNewFiles(in: addLogs(of: run, to: home))

        #expect(throws: (any Error).self) { try home.store.deleteLogs(of: run.id, of: jobID) }
        for file in RunFile.allCases {
            let log = home.store.url(of: file, in: run.id, of: jobID)
            #expect(try String(contentsOf: log, encoding: .utf8) == "\(file.rawValue) of \(run.id)\n")
        }
    }
}

/// Lets no file be created in `folder`, while its files can still be deleted.
private func denyNewFiles(in folder: URL) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/bin/chmod")
    process.arguments = ["+a", "everyone deny add_file", folder.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure("chmod +a ended with \(process.terminationStatus)") }
}

/// A run folder is also the claim of its fire time, so a link in its place stays. A link in it loses only itself, and a
/// link where a mark goes counts as the mark.
@Test func deletingTheLogsOfARunReachesNothingThroughALink() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 30, logDays: 2)
        let outside = folder.appending(component: "outside", directoryHint: .isDirectory)
        try write("kept", to: outside.appending(path: "events.jsonl"))
        try write("kept", to: outside.appending(path: "moved/stderr.log"))
        let linked = scheduled("2026-12-01T10:00:00Z")
        let holding = scheduled("2026-12-02T10:00:00Z")
        try home.add(linked, holding)
        let linkedFolder = home.store.runFolder(linked.id, of: jobID)
        try FileManager.default.moveItem(at: linkedFolder, to: outside.appending(component: "moved/\(linked.id)"))
        try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: outside.appending(component: "moved/\(linked.id)"))
        let events = home.store.url(of: .events, in: holding.id, of: jobID)
        try FileManager.default.createSymbolicLink(at: events, withDestinationURL: outside.appending(path: "events.jsonl"))
        try write("stderr", to: home.store.url(of: .stderr, in: holding.id, of: jobID))
        let stderrMark = home.store.runFolder(holding.id, of: jobID).appending(component: "stderr.log.deleted")
        try FileManager.default.createSymbolicLink(at: stderrMark, withDestinationURL: outside.appending(path: "created"))

        #expect(throws: LinkInTheWay(path: linkedFolder.path)) { try home.store.deleteLogs(of: linked.id, of: jobID) }
        try home.store.deleteLogs(of: holding.id, of: jobID)

        #expect(Files.isLink(linkedFolder))
        #expect(try names(in: outside.appending(component: "moved/\(linked.id)")) == ["run.json"], "nothing was created or deleted behind the link")
        #expect(try String(contentsOf: outside.appending(path: "events.jsonl"), encoding: .utf8) == "kept")
        #expect(!FileManager.default.fileExists(atPath: outside.appending(path: "created").path))
        #expect(try names(in: home.store.runFolder(holding.id, of: jobID)) == ["events.jsonl.deleted", "logs.deleted", "run.json", "stderr.log.deleted"])
    }
}

private let dayAgo = now.addingTimeInterval(-86_400)

@Test func leftoversThatWouldOtherwiseStayExpireOnceTheyAreMoreThanADayOld() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 3)
        let run = scheduled("2026-12-07T10:00:00Z")
        try home.add(run)
        let old = dayAgo.addingTimeInterval(-1)

        let listed = [
            try home.leftover(of: "jobs/daily-report/job.json", modified: old),
            try home.leftover(of: "jobs/daily-report/prompt.md", modified: dayAgo.addingTimeInterval(-86_400)),
            try home.leftover(of: "jobs/weekly-digest", folder: true, modified: old),
            try home.leftover(of: "jobs/daily-report", folder: true, modified: old),
            try home.leftover(of: "scheduler/heartbeat", modified: old),
        ]
        _ = try home.leftover(of: "jobs/daily-report/job.json", modified: dayAgo)
        _ = try home.leftover(of: "jobs/monthly-summary", folder: true, modified: now.addingTimeInterval(-60))
        _ = try home.leftover(of: "scheduler/heartbeat", modified: now.addingTimeInterval(-60))
        // These go when their run folder expires.
        _ = try home.leftover(of: "runs/daily-report/\(run.id)/run.json", modified: old)
        _ = try home.leftover(of: "runs/daily-report/\(run.id)/command.json", modified: old)

        #expect(try home.store.expiredLeftovers(now: now).map(\.path) == listed.map(\.path).sorted())
        #expect(try home.store.jobIDs() == [jobID])
    }
}

@Test(arguments: ["job.json", "prompt.md", "notes.v2.md", ".hidden", "주기 메모"])
func theLeftoverOfAWriteToAnyFileNameIsListed(target: String) throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 3)
        let leftover = try home.leftover(of: "jobs/daily-report/\(target)", modified: dayAgo.addingTimeInterval(-1))
        #expect(try home.store.expiredLeftovers(now: now).map(\.path) == [leftover.path])
    }
}

private let uuid = UUID().uuidString

@Test func aNameThatOnlyLooksLikeALeftoverIsNeverListed() throws {
    let nearMisses = [
        ".job.json.tmp",
        "job.json.\(uuid).tmp",
        ".job.json.\(uuid.lowercased()).tmp",
        ".job.json.\(uuid.dropLast()).tmp",
        ".job.json.{\(uuid)}.tmp",
        ".job.json-\(uuid).tmp",
        ".job.json.\(uuid).tmp.swp",
        ".job.json.\(uuid).TMP",
        ".\(uuid).tmp",
        "..\(uuid).tmp",
    ]
    try withTemporaryFolder { folder in
        let home = try Home(folder, historyDays: 3)
        let longAgo = dayAgo.addingTimeInterval(-86_400)
        for name in nearMisses {
            try home.entry(home.store.home.appending(path: "jobs/daily-report/\(name)"), modified: longAgo)
            try home.entry(home.store.home.appending(path: "jobs/\(name)"), folder: true, modified: longAgo)
            try home.entry(home.store.home.appending(path: "scheduler/\(name)"), modified: longAgo)
        }
        #expect(try home.store.expiredLeftovers(now: now) == [])
    }
}
