import Foundation
@testable import JugiCore
import Testing

private let addedAt = utc("2026-12-08T09:00:00Z")
private let now = utc("2026-12-08T10:00:30Z")
private let fire = utc("2026-12-08T10:00:00Z")
private let program = "/opt/example/bin/jugi"

private final class Starter {
    var commands: [DetachedCommand] = []
    var failing: Set<String> = []
    /// Runs as each run starts, to see the home as the run would.
    var onStart: () -> Void = {}

    func start(_ command: DetachedCommand) throws -> Int32 {
        if failing.contains(command.arguments[1]) { throw Failure("no more processes") }
        onStart()
        commands.append(command)
        return Int32(1000 + commands.count)
    }
}

private struct TickHome {
    let folder: URL
    let starter = Starter()
    var store: Store { Store(home: folder.appending(component: "home", directoryHint: .isDirectory)) }

    init(_ folder: URL, jobs: String...) throws {
        self.folder = folder
        for id in jobs { try add(id) }
    }

    func add(_ id: String, change: (inout JobSettings) -> Void = { _ in }) throws {
        var settings = JobSettings(schedule: .hourly, cwd: folder.path)
        change(&settings)
        _ = try store.addJob(JobID(id), settings: settings, prompt: "Summarize yesterday.", now: addedAt, calendar: utcCalendar)
    }

    func tick(at time: Date = now) -> (report: TickReport, warnings: [String]) {
        var warnings: [String] = []
        let report = makeTick(at: time).run { warnings.append($0) }
        return (report, warnings)
    }

    func makeTick(at time: Date = now) -> Tick {
        Tick(store: store, now: time, calendar: utcCalendar, program: program, environment: ["LANG": "C"], start: starter.start)
    }

    var started: [[String]] { starter.commands.map(\.arguments) }

    func addRun(_ run: Run) throws {
        _ = try store.claimRun(run.id, of: run.jobID)
        try store.saveRun(run)
    }
}

private func runArguments(_ id: String, _ time: String = "2026-12-08T10:00:00Z") -> [String] {
    ["run", id, "--scheduled-for", time]
}

@Test func aTickStartsExactlyTheDueJobsWithTheirFireTime() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder, jobs: "due-a", "due-b", "claimed", "attention")
        try home.add("paused")
        _ = try home.store.pauseJob(JobID("paused"), now: addedAt)
        try home.addRun(Run(id: .scheduled(for: fire), jobID: JobID("claimed"), trigger: .scheduled(for: fire), startedAt: fire, agent: .claude))
        let blocked = Run.Ending(at: utc("2026-12-08T09:31:00Z"), outcome: .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login")))
        try home.addRun(Run(id: RunID("20261208T093000Z-k3v9")!, jobID: JobID("attention"), trigger: .manual, startedAt: utc("2026-12-08T09:30:00Z"), ending: blocked, agent: .claude))

        let (report, warnings) = home.tick()

        #expect(home.started == [runArguments("due-a"), runArguments("due-b")])
        for command in home.starter.commands {
            #expect(command.executable == program)
            #expect(command.environment == ["LANG": "C", "JUGI_HOME": home.store.home.path])
        }
        #expect(report.jobs.map(\.id.rawValue) == ["attention", "claimed", "due-a", "due-b", "paused"])
        #expect(report.jobs.map(\.decision) == [.needsAttention(fire), .claimed(fire), .due(fire), .due(fire), .paused])
        #expect(report.jobs.map(\.pid) == [nil, nil, 1001, 1002, nil])
        #expect(report.problems.isEmpty)
        #expect(warnings.isEmpty)
    }
}

@Test func aSecondTickAtTheSameTimeStartsNothingOnceTheFirstClaimExists() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder, jobs: "daily-report")
        _ = home.tick()
        #expect(home.started == [runArguments("daily-report")])

        #expect(try home.store.claimRun(.scheduled(for: fire), of: JobID("daily-report")) == .claimed)
        let (report, _) = home.tick(at: now.addingTimeInterval(20))
        #expect(home.started == [runArguments("daily-report")])
        #expect(report.jobs.map(\.decision) == [.claimed(fire)])
    }
}

@Test func aTickWritesTheHeartbeatFirst() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder)
        #expect(home.store.heartbeat() == nil)
        _ = home.tick()
        #expect(home.store.heartbeat() == utc("2026-12-08T10:00:30Z"))
        #expect(home.store.schedulerHealth(userHome: folder, now: now) == .off)
    }
}

@Test func theHeartbeatIsWrittenBeforeTheFirstRunStarts() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder, jobs: "alpha", "beta")
        var heartbeats: [Date?] = []
        let store = home.store
        home.starter.onStart = { heartbeats.append(store.heartbeat()) }

        _ = home.tick()

        #expect(heartbeats == [now, now])
    }
}

@Test func aJobThatCannotBeReadOrStartedDoesNotStopTheOthers() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder, jobs: "alpha", "broken", "gamma", "omega")
        let broken = home.store.home.appending(path: "jobs/broken/job.json")
        try write("not json", to: broken)
        home.starter.failing = ["gamma"]

        let (report, warnings) = home.tick()

        #expect(home.started == [runArguments("alpha"), runArguments("omega")])
        #expect(report.problems == warnings)
        #expect(warnings.count == 2)
        #expect(warnings.first?.contains(broken.path) == true)
        #expect(warnings.last?.hasPrefix("gamma: Cannot start \(program)") == true)
        #expect(report.jobs.first { $0.id.rawValue == "broken" }?.decision == nil)
        #expect(report.jobs.first { $0.id.rawValue == "gamma" }?.decision == .due(fire))
        #expect(home.store.heartbeat() != nil)
        #expect(!report.passed, "a due run that cannot be started fails the tick")
    }
}

@Test func aJobThatCannotBeReadIsAProblemOfThatJobAndTheTickStillPasses() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder, jobs: "alpha", "broken")
        try write("not json", to: home.store.home.appending(path: "jobs/broken/job.json"))

        let (report, warnings) = home.tick()
        let plan = home.makeTick().plan()

        #expect(home.started == [runArguments("alpha")])
        #expect(warnings.count == 1 && warnings.first?.hasPrefix("broken: ") == true)
        #expect(report.passed, "the tick wrote the heartbeat, listed the jobs, and started what was due")
        #expect(plan.problems == warnings)
        #expect(plan.passed, "a dry run predicts the exit code of the tick")
    }
}

/// What a tick cannot do: write the heartbeat, or list the jobs, because a file stands where the folder belongs.
@Test(arguments: ["scheduler", "jobs"])
func aTickThatCannotDoItsOwnWorkFails(blockedFolder: String) throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder, jobs: "alpha")
        let path = home.store.home.appending(component: blockedFolder)
        try? FileManager.default.removeItem(at: path)
        try write("a file", to: path)

        let (report, warnings) = home.tick()

        #expect(!report.passed)
        #expect(report.exitCode == 1, "only a full disk gives exit code 2")
        #expect(warnings.contains { $0.hasPrefix(blockedFolder == "jobs" ? "Cannot list the jobs" : "Cannot write the heartbeat") })
        #expect(home.makeTick().plan().passed == (blockedFolder != "jobs"), "a dry run writes no heartbeat, so it fails only on the list")
    }
}

/// A home with one job whose runs expire after a day. Its newest counted run never expires, so it is a recent one.
private struct RetentionHome {
    let home: TickHome
    let id: JobID

    init(_ folder: URL) throws {
        home = try TickHome(folder)
        try home.add("daily-report") { $0.historyDays = 1; $0.catchUpMinutes = 60 }
        id = try JobID("daily-report")
        _ = try addRun("2026-12-08T09:30:00Z")
    }

    func addRun(_ time: String) throws -> URL {
        let start = utc(time)
        let run = Run(id: .scheduled(for: start), jobID: id, trigger: .scheduled(for: start), startedAt: start,
                      ending: Run.Ending(at: start.addingTimeInterval(60), outcome: .succeeded(summary: "Done.")), agent: .claude)
        try home.addRun(run)
        return home.store.home.appending(path: "runs/daily-report/\(run.id)")
    }
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

@Test func retentionDeletesExpiredRunsAtMostOnceADay() throws {
    try withTemporaryFolder { folder in
        let retention = try RetentionHome(folder)
        let first = try retention.addRun("2026-12-01T10:00:00Z")

        _ = retention.home.tick()
        #expect(!exists(first))

        let second = try retention.addRun("2026-12-02T10:00:00Z")
        _ = retention.home.tick(at: now.addingTimeInterval(23 * 3600))
        #expect(exists(second), "a second pass within a day")

        _ = retention.home.tick(at: now.addingTimeInterval(24 * 3600))
        #expect(!exists(second), "a pass a day after the first")
    }
}

@Test func retentionDeletesOnlyAfterTheDueRunsStarted() throws {
    try withTemporaryFolder { folder in
        let retention = try RetentionHome(folder)
        let expired = try retention.addRun("2026-12-01T10:00:00Z")
        var expiredAtStart: [Bool] = []
        retention.home.starter.onStart = { expiredAtStart.append(FileManager.default.fileExists(atPath: expired.path)) }

        _ = retention.home.tick()

        #expect(expiredAtStart == [true], "the due run started before retention deleted anything")
        #expect(!FileManager.default.fileExists(atPath: expired.path))
    }
}

@Test func retentionRunsWhenItsLastPassHoldsATimeAfterNowBecauseTheClockWasSetBack() throws {
    try withTemporaryFolder { folder in
        let retention = try RetentionHome(folder)
        let store = retention.home.store
        let expired = try retention.addRun("2026-12-01T10:00:00Z")
        try store.writeTime(now.addingTimeInterval(86_400), to: store.retentionFile)

        _ = retention.home.tick()

        #expect(!FileManager.default.fileExists(atPath: expired.path))
        #expect(store.time(in: store.retentionFile) == now)
    }
}

@Test func aRetentionPassIsRecordedBeforeItsFirstDeletionSoAPassThatStopsWaitsForTheNextDay() throws {
    try withTemporaryFolder { folder in
        let retention = try RetentionHome(folder)
        let store = retention.home.store
        let old = try retention.addRun("2026-12-01T10:00:00Z")
        let runs = old.deletingLastPathComponent().path
        #expect(chmod(runs, 0o500) == 0)
        defer { chmod(runs, 0o700) }

        var warnings: [String] = []
        var recordedWhenTheDeletionFailed: Date?
        _ = retention.home.makeTick().run { warning in
            warnings.append(warning)
            recordedWhenTheDeletionFailed = store.time(in: store.retentionFile)
        }
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("daily-report: Retention stopped:") == true)
        #expect(recordedWhenTheDeletionFailed == now)
        #expect(exists(old))
        #expect(chmod(runs, 0o700) == 0)

        #expect(retention.home.tick(at: now.addingTimeInterval(60)).warnings.isEmpty)
        #expect(exists(old), "the stopped pass counts as the day's pass, so the next minute does not try again")

        _ = retention.home.tick(at: now.addingTimeInterval(24 * 3600))
        #expect(!exists(old), "the next day's pass finishes it")
    }
}

/// A home with one job that keeps the logs of its runs for 2 days and their records for 30.
private struct LogHome {
    let home: TickHome
    let id: JobID

    init(_ folder: URL) throws {
        home = try TickHome(folder)
        try home.add("daily-report") { $0.logDays = 2 }
        id = try JobID("daily-report")
    }

    /// A run that started at `time`, with the logs that an agent that started leaves.
    func addRun(_ time: String, _ outcome: Outcome = .succeeded(summary: "Done.")) throws -> URL {
        let start = utc(time)
        let run = Run(id: .scheduled(for: start), jobID: id, trigger: .scheduled(for: start), startedAt: start,
                      ending: Run.Ending(at: start.addingTimeInterval(60), outcome: outcome), agent: .claude)
        try home.addRun(run)
        let folder = home.store.runFolder(run.id, of: id)
        for file in [RunFile.command, .events, .stderr] { try write("\(file.rawValue)\n", to: folder.appending(component: file.rawValue)) }
        return folder
    }
}

private func hasLogs(_ runFolder: URL) -> Bool {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: runFolder.path)) ?? []
    return Set(names) == ["command.json", "events.jsonl", "run.json", "stderr.log"]
}

private func lostItsLogs(_ runFolder: URL) -> Bool {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: runFolder.path)) ?? []
    return Set(names) == ["command.json.deleted", "events.jsonl.deleted", "logs.deleted", "run.json", "stderr.log.deleted"]
}

@Test func retentionDeletesTheLogsOfRunsOlderThanLogDaysOnceADayAndKeepsTheirRecords() throws {
    try withTemporaryFolder { folder in
        let logs = try LogHome(folder)
        let old = try logs.addRun("2026-12-06T10:00:00Z")
        let recent = try logs.addRun("2026-12-07T09:00:00Z")

        #expect(logs.home.tick().warnings.isEmpty)
        #expect(lostItsLogs(old))
        #expect(hasLogs(recent))

        _ = logs.home.tick(at: now.addingTimeInterval(23 * 3600))
        #expect(hasLogs(recent), "a second pass within a day")
        _ = logs.home.tick(at: now.addingTimeInterval(24 * 3600))
        #expect(lostItsLogs(recent), "a pass a day after the first")
        #expect(lostItsLogs(old))
    }
}

/// The menu bar app explains a precheck's block from its precheck.log, and jugi logs shows what the agent did before it
/// was blocked, so the logs of the run that the job needs attention for stay, also while the job is paused.
@Test func retentionKeepsTheLogsOfTheRunThatTheJobNeedsAttentionForUntilTheJobIsResumed() throws {
    try withTemporaryFolder { folder in
        let logs = try LogHome(folder)
        let blocked = try logs.addRun("2026-12-08T09:30:00Z", .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login")))
        _ = try logs.home.store.pauseJob(logs.id, now: utc("2026-12-08T09:30:30Z"))
        let day = 86_400.0

        _ = logs.home.tick(at: now.addingTimeInterval(3 * day))
        #expect(hasLogs(blocked), "the job was paused while the run was going, and the run ended blocked")
        _ = logs.home.tick(at: now.addingTimeInterval(4 * day))
        #expect(hasLogs(blocked), "a second pass a day later")

        _ = try logs.home.store.resumeJob(logs.id, now: now.addingTimeInterval(4 * day + 60))
        _ = logs.home.tick(at: now.addingTimeInterval(5 * day))
        #expect(lostItsLogs(blocked))
    }
}

/// The first tick after the Mac wakes can start the run of a fire time older than logDays that is still within the
/// catch-up window, and then run the day's pass while that run writes its first run.json. Deleting what it writes would
/// end the run before its agent starts.
@Test func theDaysPassLeavesTheRunOfALateFireTimeThatTheSameTickStarted() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder)
        let weekly = try CronSchedule("0 10 * * 2")
        try home.add("weekly-digest") { $0.schedule = weekly; $0.catchUpMinutes = 2880; $0.logDays = 1 }
        let id = try JobID("weekly-digest")
        let store = home.store
        let claim = store.runFolder(.scheduled(for: fire), of: id)
        let record = Files.temporaryName(for: claim.appending(component: "run.json"))
        home.starter.onStart = {
            // What the run does first: it claims its fire time and starts to write its run.json.
            _ = try? store.claimRun(.scheduled(for: fire), of: id)
            try? write("{\"schemaVersion\": 1, ", to: record)
        }

        let (report, warnings) = home.tick(at: fire.addingTimeInterval(25 * 3600))

        #expect(report.jobs.map(\.decision) == [.due(fire)])
        #expect(warnings.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: claim.path)
        #expect(left == [record.lastPathComponent])
    }
}

@Test func aPassThatCannotDeleteTheLogsOfARunStopsForThatJobAndTheNextDaysPassFinishesIt() throws {
    try withTemporaryFolder { folder in
        let logs = try LogHome(folder)
        let old = try logs.addRun("2026-12-05T10:00:00Z")
        #expect(chmod(old.path, 0o500) == 0)
        defer { chmod(old.path, 0o700) }

        let (report, warnings) = logs.home.tick()
        #expect(warnings.count == 1)
        #expect(warnings.first?.hasPrefix("daily-report: Retention stopped:") == true)
        #expect(report.problems == warnings)
        #expect(hasLogs(old))

        #expect(chmod(old.path, 0o700) == 0)
        _ = logs.home.tick(at: now.addingTimeInterval(86_400))
        #expect(lostItsLogs(old))
    }
}

/// A run folder is also the claim of its fire time, so a link in its place stays, and the pass goes on to the other runs.
@Test func theLogPassSkipsARunFolderThatIsALinkAndGoesOn() throws {
    try withTemporaryFolder { folder in
        let logs = try LogHome(folder)
        let linked = try logs.addRun("2026-12-04T10:00:00Z")
        let old = try logs.addRun("2026-12-05T10:00:00Z")
        let moved = folder.appending(component: "outside/moved", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: linked, to: moved)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: moved)
        try write("", to: moved.appending(component: "logs.deleted"))

        let (_, warnings) = logs.home.tick()

        #expect(warnings == ["Retention skipped what lies behind \(linked.path), because it is a symbolic link."], "even with logs.deleted behind it")
        #expect(Files.isLink(linked))
        let behind = Set(try FileManager.default.contentsOfDirectory(atPath: moved.path))
        #expect(behind == ["command.json", "events.jsonl", "logs.deleted", "run.json", "stderr.log"], "nothing changed behind the link")
        #expect(lostItsLogs(old))
    }
}

/// Where a test puts a symbolic link to a folder outside the home, in a home whose retention is due.
enum LinkPlace: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case runs, runsOfTheJob, jobs, jobFolder, aRunFolder, insideARunFolder, theHome

    var testDescription: String { rawValue }

    /// The path below the home that the link replaces, or nil for the cases that only lose a link.
    var skippedPath: String? {
        switch self {
        case .runs: "runs"
        case .runsOfTheJob: "runs/daily-report"
        case .jobs: "jobs"
        case .jobFolder: "jobs/daily-report"
        case .aRunFolder, .insideARunFolder, .theHome: nil
        }
    }
}

/// Every path under `folder` with the bytes of each file, so that a change anywhere shows.
private func tree(_ folder: URL) throws -> [String: Data?] {
    var found: [String: Data?] = [:]
    for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
        let isFolder = (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true
        found[String(url.path.dropFirst(folder.path.count))] = isFolder ? nil : try Data(contentsOf: url)
    }
    return found
}

@Test(arguments: LinkPlace.allCases)
func retentionDeletesNothingThatItReachesThroughALinkBelowTheHome(_ place: LinkPlace) throws {
    try withTemporaryFolder { folder in
        let retention = try RetentionHome(folder)
        let store = retention.home.store
        let home = store.home
        let expired = try retention.addRun("2026-12-01T10:00:00Z")
        let old = utc("2026-12-06T10:00:00Z")
        var leftovers: [URL] = []
        for (path, isFolder) in [("jobs/weekly-digest", true), ("jobs/daily-report/job.json", false), ("scheduler/heartbeat", false)] {
            let leftover = Files.temporaryName(for: home.appending(path: path))
            try write("left over", to: isFolder ? leftover.appending(component: "job.json") : leftover)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: leftover.path)
            leftovers.append(leftover)
        }
        let outside = folder.appending(component: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        func link(_ path: String, to target: URL) throws {
            let place = path.isEmpty ? home : home.appending(path: path)
            try FileManager.default.moveItem(at: place, to: target)
            try FileManager.default.createSymbolicLink(at: place, withDestinationURL: target)
        }
        switch place {
        case .runs, .runsOfTheJob, .jobs, .jobFolder:
            try link(place.skippedPath!, to: outside.appending(component: "moved"))
        case .aRunFolder:
            try link("runs/daily-report/\(expired.lastPathComponent)", to: outside.appending(component: "moved"))
        case .insideARunFolder:
            try write("kept", to: outside.appending(path: "notes/kept.txt"))
            try FileManager.default.createSymbolicLink(at: expired.appending(component: "notes"), withDestinationURL: outside.appending(component: "notes"))
        case .theHome:
            try link("", to: folder.appending(component: "real-home"))
        }
        let outsideBefore = try tree(outside)

        let (report, warnings) = retention.home.tick()

        #expect(try tree(outside) == outsideBefore, "nothing outside the home changed")
        #expect(report.problems == warnings)
        if let skipped = place.skippedPath {
            #expect(warnings == ["Retention skipped what lies behind \(home.path)/\(skipped), because it is a symbolic link."])
        } else {
            #expect(warnings.isEmpty)
        }
        func gone(_ url: URL) -> Bool { var info = stat(); return lstat(url.path, &info) != 0 && errno == ENOENT }
        #expect(gone(expired) == ![.runs, .runsOfTheJob].contains(place), "the expired run goes unless it lies behind the link")
        #expect(gone(leftovers[0]) == (place != .jobs))
        #expect(gone(leftovers[1]) == ![.jobs, .jobFolder].contains(place))
        #expect(gone(leftovers[2]), "the pass goes on past a link")
    }
}

@Test func aDryRunDecidesEachJobAndChangesNothing() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder, jobs: "daily-report")
        try write(String(repeating: "x", count: Tick.tickLogLimit + 1), to: home.store.home.appending(path: "scheduler/tick.log"))
        func snapshot() throws -> [String: Date] {
            var files: [String: Date] = [:]
            for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])! {
                files[url.path] = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            return files
        }
        let before = try snapshot()
        #expect(home.makeTick().plan().jobs.map(\.decision) == [.due(fire)])
        #expect(home.starter.commands.isEmpty)
        #expect(try snapshot() == before)
    }
}

@Test func theTickLogIsCopiedToTickLogOldAndEmptiedOnceItPassesTheLimit() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder)
        let log = home.store.home.appending(path: "scheduler/tick.log")
        let old = home.store.home.appending(path: "scheduler/tick.log.old")
        try write(String(repeating: "x", count: Tick.tickLogLimit), to: log)
        _ = home.tick()
        #expect(try Data(contentsOf: log).count == Tick.tickLogLimit, "a log at the limit stays")

        try write(String(repeating: "y", count: Tick.tickLogLimit + 1), to: log)
        try write("older", to: old)
        _ = home.tick()
        #expect(try Data(contentsOf: log).isEmpty)
        #expect(try Data(contentsOf: old) == Data(String(repeating: "y", count: Tick.tickLogLimit + 1).utf8))
    }
}

/// A run that is still going writes to the tick.log that launchd opened for the tick that started it.
@Test func aLongRunsLateErrorStaysInTheTickLogAfterTwoRotations() throws {
    try withTemporaryFolder { folder in
        let home = try TickHome(folder)
        let log = home.store.home.appending(path: "scheduler/tick.log")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        // launchd opens tick.log for each tick with O_APPEND, and creates it when it is missing.
        func launchdOpens() -> Int32 { open(log.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644) }
        let run = launchdOpens()
        defer { close(run) }
        for _ in 1...2 {
            let tick = launchdOpens()
            let lines = String(repeating: "z", count: Tick.tickLogLimit + 1)
            #expect(Darwin.write(tick, lines, lines.utf8.count) == lines.utf8.count)
            close(tick)
            _ = home.tick()
        }

        let late = "late error\n"
        #expect(Darwin.write(run, late, late.utf8.count) == late.utf8.count)
        #expect(try String(contentsOf: log, encoding: .utf8) == late)
    }
}

@Test func aDetachedRunLeadsItsOwnSessionWithNoInputOrOutputAndThisProcesssStandardError() throws {
    try withTemporaryFolder { folder in
        func seen(_ name: String) -> URL { folder.appending(component: name) }
        try executable(shell: """
            [ /dev/fd/0 -ef /dev/null ] && [ /dev/fd/1 -ef /dev/null ] && : > \(seen("null").path)
            echo "from the run" >&2
            printf '%s' "$JUGI_HOME" > \(seen("home").path)
            : > \(seen("ready").path)
            while [ ! -e \(seen("go").path) ]; do sleep 0.05; done
            """, at: seen("child"))
        let log = open(seen("tick.log").path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        let saved = dup(STDERR_FILENO)
        dup2(log, STDERR_FILENO)
        let started = Result { try startDetached(DetachedCommand(executable: seen("child").path, arguments: [], environment: ["JUGI_HOME": "/srv/jugi"])) }
        dup2(saved, STDERR_FILENO)
        close(saved)
        close(log)
        let pid = try started.get()
        let deadline = Date().addingTimeInterval(30)
        while !FileManager.default.fileExists(atPath: seen("ready").path), Date() < deadline { usleep(20_000) }
        #expect(getsid(pid) == pid, "it leads a session of its own")
        #expect(getpgid(pid) == pid)
        try write("", to: seen("go"))
        var status: Int32 = 0
        #expect(waitpid(pid, &status, 0) == pid)
        #expect(status == 0)

        #expect(try String(contentsOf: seen("tick.log"), encoding: .utf8).contains("from the run\n"))
        #expect(FileManager.default.fileExists(atPath: seen("null").path), "standard input and output are /dev/null")
        #expect(try String(contentsOf: seen("home"), encoding: .utf8) == "/srv/jugi")
    }
}

@Test func aDetachedRunGetsNoDescriptorOfThisProcessButItsStandardStreams() throws {
    try withTemporaryFolder { folder in
        func seen(_ name: String) -> URL { folder.appending(component: name) }
        try write("", to: seen("open"))
        // Without O_CLOEXEC, as a library in the tick could leave one.
        let leak = open(seen("open").path, O_RDONLY)
        defer { close(leak) }
        try executable(shell: "[ -e /dev/fd/\(leak) ] && : > \(seen("leaked").path); : > \(seen("done").path)", at: seen("child"))

        let pid = try startDetached(DetachedCommand(executable: seen("child").path, arguments: [], environment: [:]))
        var status: Int32 = 0
        #expect(waitpid(pid, &status, 0) == pid)

        #expect(FileManager.default.fileExists(atPath: seen("done").path))
        #expect(!FileManager.default.fileExists(atPath: seen("leaked").path), "descriptor \(leak) of the tick stayed out of the run")
    }
}

@Test func aTickReportPrintsAsJSONWithEveryKeyAlwaysPresent() throws {
    let report = TickReport(
        jobs: [
            JobTick(id: try JobID("daily-report"), decision: .due(utc("2026-12-08T10:00:00Z")), pid: 4242, problem: nil),
            JobTick(id: try JobID("weekly-sync"), decision: .superseded(utc("2026-12-08T10:00:00Z"), by: RunID("20261208T100105Z-k3v9")!)),
            JobTick(id: try JobID("broken"), problem: "broken: job.json is not JSON."),
        ],
        problems: ["broken: job.json is not JSON."]
    )
    #expect(report.json(now: utc("2026-12-08T10:00:30Z")).serialized(expandedLevels: 2) == #"""
        {
          "time": "2026-12-08T10:00:30Z",
          "passed": true,
          "jobs": [
            {"id": "daily-report", "decision": {"kind": "due", "fireTime": "2026-12-08T10:00:00Z"}, "pid": 4242, "problem": null},
            {"id": "weekly-sync", "decision": {"kind": "superseded", "fireTime": "2026-12-08T10:00:00Z", "byRunId": "20261208T100105Z-k3v9"}, "pid": null, "problem": null},
            {"id": "broken", "decision": null, "pid": null, "problem": "broken: job.json is not JSON."}
          ],
          "problems": [
            "broken: job.json is not JSON."
          ]
        }
        """#)
}
