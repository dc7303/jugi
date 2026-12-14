import Foundation
import JugiCore
import Testing

private let jobID = try! JobID("daily-report")
private let gitHubLogin = Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login")

/// A scheduled run that started four seconds after its fire time. With an outcome and no `ended`, it ran a minute.
private func scheduled(_ fire: String, ended: String? = nil, _ outcome: Outcome? = nil) -> Run {
    let fireTime = utc(fire)
    let start = fireTime.addingTimeInterval(4)
    return Run(
        id: .scheduled(for: fireTime), jobID: jobID, trigger: .scheduled(for: fireTime), startedAt: start,
        ending: outcome.map { Run.Ending(at: ended.map(utc) ?? start.addingTimeInterval(60), outcome: $0) }, agent: .claude
    )
}

private func manual(started: String, ended: String? = nil, _ outcome: Outcome? = nil) -> Run {
    let start = utc(started)
    return Run(
        id: RunID(String(RunID.scheduled(for: start).rawValue.dropLast()) + "m")!, jobID: jobID, trigger: .manual,
        startedAt: start, ending: outcome.map { Run.Ending(at: utc(ended!), outcome: $0) }, agent: .claude
    )
}

private let succeeded = Outcome.succeeded(summary: "Posted the report.")

struct DueCase: CustomTestStringConvertible, Sendable {
    let name: String
    var schedule = "0 * * * *"
    var armedAt = "2026-12-08T08:30:00Z"
    var catchUpMinutes = 720
    var paused = false
    var runs: [Run] = []
    /// Fire times whose run folder exists without a `run.json`.
    var claims: [String] = []
    /// The job lock is held, as it is while a run is going.
    var lockHeld = false
    let now: String
    let expected: FireDecision

    var testDescription: String { name }
}

private let rerun = manual(started: "2026-12-08T09:50:00Z")
private let lateManual = manual(started: "2026-12-08T10:00:30Z")
private let afterMissedFire = manual(started: "2026-12-08T10:31:00Z", ended: "2026-12-08T10:35:00Z", succeeded)
private let endedAtFire = manual(started: "2026-12-08T09:58:00Z", ended: "2026-12-08T10:00:00Z", succeeded)

private let cases: [DueCase] = [
    DueCase(name: "a fire time is due at that time", now: "2026-12-08T10:00:00Z", expected: .due(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a fire time is due a few seconds after it", now: "2026-12-08T10:00:03Z", expected: .due(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a paused job is not due", paused: true, now: "2026-12-08T10:00:03Z", expected: .paused),
    DueCase(name: "a paused job with a run going is not due", paused: true, runs: [rerun], lockHeld: true,
            now: "2026-12-08T10:00:03Z", expected: .paused),
    DueCase(name: "a job that needs attention is not due", runs: [scheduled("2026-12-08T09:00:00Z", .blocked(gitHubLogin))],
            now: "2026-12-08T10:00:03Z", expected: .needsAttention(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a block that ended before armedAt does not stop the job", armedAt: "2026-12-08T09:30:00Z",
            runs: [scheduled("2026-12-08T09:00:00Z", .blocked(gitHubLogin))],
            now: "2026-12-08T10:00:03Z", expected: .due(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a claimed fire time is not due again", claims: ["2026-12-08T10:00:00Z"],
            now: "2026-12-08T10:00:30Z", expected: .claimed(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a fire time with a skipped record is not due again", runs: [scheduled("2026-12-08T10:00:00Z", .skipped(.overlap))],
            now: "2026-12-08T10:00:30Z", expected: .claimed(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a fire time that already ran is not due again", runs: [scheduled("2026-12-08T10:00:00Z", succeeded)],
            now: "2026-12-08T10:30:00Z", expected: .claimed(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a fire time at armedAt is not due", armedAt: "2026-12-08T10:00:00Z",
            now: "2026-12-08T10:00:03Z", expected: .beforeArmedAt(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a fire time a second after armedAt is due", armedAt: "2026-12-08T09:59:59Z",
            now: "2026-12-08T10:00:03Z", expected: .due(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a fire time exactly catchUpMinutes old is due", schedule: "0 10 * * *", armedAt: "2026-12-07T09:00:00Z",
            catchUpMinutes: 60, now: "2026-12-08T11:00:00Z", expected: .due(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a fire time a second older than catchUpMinutes is too late", schedule: "0 10 * * *",
            armedAt: "2026-12-07T09:00:00Z", catchUpMinutes: 60,
            now: "2026-12-08T11:00:01Z", expected: .tooLate(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "after a sleep, only the latest fire time is due", runs: [scheduled("2026-12-08T09:00:00Z", succeeded)],
            now: "2026-12-08T15:00:20Z", expected: .due(utc("2026-12-08T15:00:00Z"))),
    DueCase(name: "after a sleep longer than catchUpMinutes, nothing is due", schedule: "0 10 * * *", armedAt: "2026-12-04T09:00:00Z",
            runs: [scheduled("2026-12-05T10:00:00Z", succeeded)],
            now: "2026-12-08T09:00:00Z", expected: .tooLate(utc("2026-12-07T10:00:00Z"))),
    DueCase(name: "a successful manual run after a missed fire time supersedes it", schedule: "0 10 * * *",
            armedAt: "2026-12-07T09:00:00Z", runs: [afterMissedFire],
            now: "2026-12-08T10:36:00Z", expected: .superseded(utc("2026-12-08T10:00:00Z"), by: afterMissedFire.id)),
    DueCase(name: "a run that ended exactly at the fire time supersedes it", runs: [endedAtFire],
            now: "2026-12-08T10:00:03Z", expected: .superseded(utc("2026-12-08T10:00:00Z"), by: endedAtFire.id)),
    DueCase(name: "a run that ended a second before the fire time does not",
            runs: [manual(started: "2026-12-08T09:58:00Z", ended: "2026-12-08T09:59:59Z", succeeded)],
            now: "2026-12-08T10:00:03Z", expected: .due(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a fire time after the start of a run that is going is due, so the runner records it skipped",
            runs: [scheduled("2026-12-08T09:00:00Z")], lockHeld: true,
            now: "2026-12-08T10:00:03Z", expected: .due(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a run that is going and started after the fire time supersedes it", runs: [lateManual], lockHeld: true,
            now: "2026-12-08T10:00:45Z", expected: .superseded(utc("2026-12-08T10:00:00Z"), by: lateManual.id)),
    DueCase(name: "a run that stopped without an outcome ended when it started", runs: [scheduled("2026-12-08T09:00:00Z")],
            now: "2026-12-08T10:00:03Z", expected: .due(utc("2026-12-08T10:00:00Z"))),
    DueCase(name: "a run that stopped without an outcome after the fire time supersedes it", runs: [lateManual],
            now: "2026-12-08T10:00:45Z", expected: .superseded(utc("2026-12-08T10:00:00Z"), by: lateManual.id)),
    DueCase(name: "while a rerun of a blocked job is going, the status is running, so the fire time is due",
            runs: [scheduled("2026-12-08T09:00:00Z", .blocked(gitHubLogin)), rerun], lockHeld: true,
            now: "2026-12-08T10:00:03Z", expected: .due(utc("2026-12-08T10:00:00Z"))),
]

private struct Home {
    let folder: URL
    var store: Store { Store(home: folder.appending(component: "home", directoryHint: .isDirectory)) }

    @discardableResult
    func addJob(schedule: String = "0 * * * *", armedAt: String, catchUpMinutes: Int = 720) throws -> Job {
        var settings = JobSettings(name: "Daily report", schedule: try CronSchedule(schedule), cwd: folder.path)
        settings.catchUpMinutes = catchUpMinutes
        return try store.addJob(jobID, settings: settings, prompt: "Summarize yesterday.", now: utc(armedAt), calendar: utcCalendar)
    }

    func add(_ run: Run) throws {
        #expect(try store.claimRun(run.id, of: jobID) == .claimed)
        try store.saveRun(run)
    }

    func decision(at now: Date, calendar: Calendar = utcCalendar) throws -> FireDecision {
        try store.fireDecision(for: store.loadJob(jobID), now: now, calendar: calendar)
    }
}

@Test(arguments: cases)
func fireDecision(_ test: DueCase) throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        try home.addJob(schedule: test.schedule, armedAt: test.armedAt, catchUpMinutes: test.catchUpMinutes)
        if test.paused { _ = try home.store.pauseJob(jobID, now: utc(test.now)) }
        for run in test.runs { try home.add(run) }
        for fire in test.claims { #expect(try home.store.claimRun(.scheduled(for: utc(fire)), of: jobID) == .claimed) }
        let lock = test.lockHeld ? try home.store.lock(of: jobID).tryAcquire() : nil
        defer { lock?.release() }
        #expect((lock != nil) == test.lockHeld)
        #expect(try home.decision(at: utc(test.now)) == test.expected)
    }
}

/// Ticks once a minute, with a gap, and records a run for each fire time that comes out due, the way the runner does.
private func dueFireTimes(_ home: Home, ticks: [Date], calendar: Calendar) throws -> [Date] {
    var due: [Date] = []
    for tick in ticks {
        guard case .due(let fire) = try home.decision(at: tick, calendar: calendar) else { continue }
        due.append(fire)
        let run = Run(
            id: .scheduled(for: fire), jobID: jobID, trigger: .scheduled(for: fire), startedAt: tick,
            ending: .init(at: tick.addingTimeInterval(30), outcome: succeeded), agent: .claude
        )
        try home.add(run)
    }
    return due
}

private func ticks(from start: String, to end: String) -> [Date] {
    stride(from: utc(start).timeIntervalSince1970, through: utc(end).timeIntervalSince1970, by: 60).map { Date(timeIntervalSince1970: $0) }
}

@Test func aMacThatSleptThroughFiveFireTimesRunsOnlyTheLatestOnceAfterItWakes() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        try home.addJob(armedAt: "2026-12-08T08:30:00Z")
        let awake = ticks(from: "2026-12-08T08:30:03Z", to: "2026-12-08T09:59:03Z") + ticks(from: "2026-12-08T15:00:20Z", to: "2026-12-08T16:30:20Z")
        #expect(try dueFireTimes(home, ticks: awake, calendar: utcCalendar) == [
            utc("2026-12-08T09:00:00Z"), utc("2026-12-08T15:00:00Z"), utc("2026-12-08T16:00:00Z"),
        ])
    }
}

@Test func aLocalTimeThatOccursTwiceRunsOnce() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        // 01:30 occurs twice in New York on 2026-11-01: at 05:30 UTC in daylight time, then at 06:30 UTC in standard time.
        try home.addJob(schedule: "30 1 * * *", armedAt: "2026-10-31T12:00:00Z")
        let newYork = calendar("America/New_York")
        #expect(try dueFireTimes(home, ticks: ticks(from: "2026-11-01T04:00:03Z", to: "2026-11-01T08:00:03Z"), calendar: newYork)
            == [utc("2026-11-01T05:30:00Z")])
    }
}

@Test func aScheduleWithNoFireTimeIsNeverDue() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        try home.addJob(armedAt: "2026-12-08T08:30:00Z")
        // jugi add refuses such a schedule, so only a hand edit of job.json makes one.
        let file = home.store.home.appending(path: "jobs/daily-report/job.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        try text.replacingOccurrences(of: "0 * * * *", with: "0 0 31 2 *").write(to: file, atomically: true, encoding: .utf8)
        #expect(try home.decision(at: utc("2026-12-08T10:00:03Z")) == .noFireTime)
    }
}

@Test func aDecisionThatTheFirstChecksSettleReadsNoRunRecord() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        try home.addJob(schedule: "0 10 * * *", armedAt: "2026-12-07T09:00:00Z", catchUpMinutes: 60)
        try home.add(scheduled("2026-12-08T10:00:00Z", succeeded))
        let unreadable = manual(started: "2026-12-08T10:30:00Z")
        #expect(try home.store.claimRun(unreadable.id, of: jobID) == .claimed)
        try write("not json", to: home.store.home.appending(path: "runs/daily-report/\(unreadable.id)/run.json"))

        #expect(try home.decision(at: utc("2026-12-08T10:40:00Z")) == .claimed(utc("2026-12-08T10:00:00Z")))
        #expect(try home.decision(at: utc("2026-12-09T11:00:01Z")) == .tooLate(utc("2026-12-09T10:00:00Z")))
        _ = try home.store.resumeJob(jobID, now: utc("2026-12-09T10:30:00Z"))
        #expect(try home.decision(at: utc("2026-12-09T10:40:00Z")) == .beforeArmedAt(utc("2026-12-09T10:00:00Z")))
        _ = try home.store.pauseJob(jobID, now: utc("2026-12-09T11:00:00Z"))
        #expect(try home.decision(at: utc("2026-12-10T10:00:03Z")) == .paused)

        _ = try home.store.resumeJob(jobID, now: utc("2026-12-09T12:00:00Z"))
        let error = #expect(throws: JugiError.self) { try home.decision(at: utc("2026-12-10T10:00:03Z")) }
        guard case .invalidFile(let path, _) = error else {
            Issue.record("expected the unreadable run to be read and rejected, got \(String(describing: error))")
            return
        }
        #expect(path.hasSuffix("runs/daily-report/\(unreadable.id)/run.json"))
    }
}
