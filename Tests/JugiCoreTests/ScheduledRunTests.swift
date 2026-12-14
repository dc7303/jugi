import Foundation
@testable import JugiCore
import Testing

/// What a scheduled run does once it holds the job lock, when the runs before it or the job changed after the tick
/// found its fire time due. The runner's clock is 30 seconds past the fire time.
private let fireTime = utc("2026-12-08T10:00:00Z")
private let blockedOnGitHub = Outcome.blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "Run gh auth login."))
private let doneByHand = Outcome.succeeded(summary: "Done by hand.")

/// Writes the record that a run of the fixture's job left, as if that run had claimed its folder, started, and
/// ended, or died when `ending` is nil.
@discardableResult
private func record(
    _ fixture: RunFixture, _ id: RunID, trigger: Trigger = .manual, startedAt: Date, ending: Run.Ending?
) throws -> Run {
    let run = Run(id: id, jobID: fixture.id, trigger: trigger, startedAt: startedAt, ending: ending, agent: .claude)
    #expect(try fixture.store.claimRun(id, of: fixture.id) == .claimed)
    try fixture.store.saveRun(run)
    return run
}

@discardableResult
private func manualRun(_ fixture: RunFixture, from start: String, to end: String?, _ outcome: Outcome) throws -> Run {
    let startedAt = utc(start)
    return try record(fixture, .manual(startedAt: startedAt), startedAt: startedAt, ending: end.map { Run.Ending(at: utc($0), outcome: outcome) })
}

/// A run that ended at or after the fire time was going at it, so the tick could not see how it ended. The run for
/// that time is skipped, and the earlier run stays the one that the job's status shows.
@Test(arguments: [
    ("2026-12-08T10:00:00Z", blockedOnGitHub),
    ("2026-12-08T10:00:00Z", doneByHand),
    ("2026-12-08T10:00:20Z", Outcome.failed(exitCode: 1, message: "Failed.")),
])
func aScheduledRunAfterARunThatEndedAtOrAfterItsFireTimeIsSkippedAsOverlap(endedAt: String, outcome: Outcome) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        try manualRun(fixture, from: "2026-12-08T09:59:30Z", to: endedAt, outcome)
        let before = try fixture.status()

        let report = try fixture.runner().run(fixture.id, trigger: .scheduled(for: fireTime))
        #expect(try fixture.outcome(of: report) == .skipped(.overlap))
        #expect(!fixture.agentStarted)
        #expect(try fixture.status() == before)
    }
}

/// The same holds for a run that died while it was going: status ends it when it started.
@Test func aScheduledRunAfterARunThatDiedAfterItsFireTimeIsSkippedAsOverlap() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        // A scheduled run that started late, and so has an older id than the fire time's.
        let late = RunID.scheduled(for: utc("2026-12-08T09:00:00Z"))
        try record(fixture, late, trigger: .scheduled(for: utc("2026-12-08T09:00:00Z")), startedAt: utc("2026-12-08T10:00:05Z"), ending: nil)

        let report = try fixture.runner().run(fixture.id, trigger: .scheduled(for: fireTime))
        #expect(try fixture.outcome(of: report) == .skipped(.overlap))
        #expect(!fixture.agentStarted)
    }
}

/// A run that ended, or died, before the fire time does not stop it, unless the job needs attention.
@Test(arguments: [
    ("2026-12-08T09:59:30Z", "2026-12-08T09:59:59Z", doneByHand),
    ("2026-12-08T09:59:30Z", "2026-12-08T09:59:59Z", Outcome.failed(exitCode: 1, message: "Failed.")),
    ("2026-12-08T09:59:30Z", nil, doneByHand),
] as [(String, String?, Outcome)])
func aScheduledRunAfterARunThatEndedBeforeItsFireTimeStarts(start: String, end: String?, outcome: Outcome) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        try manualRun(fixture, from: start, to: end, outcome)

        let report = try fixture.runner().run(fixture.id, trigger: .scheduled(for: fireTime))
        #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
    }
}

/// A block that counts makes the job wait for a person. The tick can find the fire time due only from a record that
/// the blocked run had not finished writing, so the run for that time is skipped. A block from before the job was
/// last armed does not count.
@Test(arguments: [(nil, false), ("2026-12-08T09:59:58Z", false), ("2026-12-08T09:59:59Z", true)] as [(String?, Bool)])
func aScheduledRunAfterABlockThatCountsIsSkippedAsOverlap(resumedAt: String?, starts: Bool) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        try manualRun(fixture, from: "2026-12-08T09:59:30Z", to: "2026-12-08T09:59:59Z", blockedOnGitHub)
        if let resumedAt { _ = try fixture.store.resumeJob(fixture.id, now: utc(resumedAt)) }

        let report = try fixture.runner().run(fixture.id, trigger: .scheduled(for: fireTime))
        let expected = starts ? Outcome.succeeded(summary: "Summarized 3 pull requests.") : .skipped(.overlap)
        #expect(try fixture.outcome(of: report) == expected)
        #expect(fixture.agentStarted == starts)
    }
}

/// A scheduled run that cannot read the record of an older run cannot tell whether that run decides anything. It
/// stops with an error that names the file, and it leaves no claim behind, so each later attempt does the same.
@Test func aScheduledRunThatCannotReadAnOlderRecordNamesItAndLeavesNothingBehind() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let older = try manualRun(fixture, from: "2026-12-08T09:59:30Z", to: "2026-12-08T09:59:40Z", doneByHand)
        let file = fixture.store.runFile(older.id, of: fixture.id)
        try write("{", to: file)

        let error = #expect(throws: JugiError.self) { try fixture.runner().run(fixture.id, trigger: .scheduled(for: fireTime)) }
        guard case .invalidFile(let path, _)? = error else {
            Issue.record("expected an error that names the file, got \(String(describing: error))")
            return
        }
        #expect(path == file.path)
        #expect(try fixture.store.runIDs(of: fixture.id) == [older.id])
        #expect(!fixture.agentStarted)
    }
}

/// Only a run that ran decides anything. A skipped record, newer or older, and a newer claim that has no record yet
/// are passed over.
@Test func skippedRunsAndClaimsNeverStopAScheduledRun() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        // The run for an older fire time, which started late and found the lock held.
        let older = utc("2026-12-08T09:00:00Z")
        let skippedAt = utc("2026-12-08T10:00:05Z")
        try record(fixture, .scheduled(for: older), trigger: .scheduled(for: older), startedAt: skippedAt, ending: .init(at: skippedAt, outcome: .skipped(.overlap)))
        // A newer manual run that found the lock held, and one that has claimed its folder and not yet started.
        try manualRun(fixture, from: "2026-12-08T10:00:10Z", to: "2026-12-08T10:00:10Z", .skipped(.overlap))
        #expect(try fixture.store.claimRun(.manual(startedAt: utc("2026-12-08T10:00:20Z")), of: fixture.id) == .claimed)

        let report = try fixture.runner().run(fixture.id, trigger: .scheduled(for: fireTime))
        #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
    }
}

/// A person may pause the job, resume it, or change its schedule after step one loaded it. The scheduler would not
/// start the fire time then, so the run leaves nothing behind and says why. A pause says so even when the job was
/// armed after the fire time too, because resuming it is what the person has to do.
@Test(arguments: [
    ("paused", .paused), ("resumed at the fire time", .beforeArmedAt), ("resumed after it", .beforeArmedAt),
    ("resumed after it, then paused", .paused), ("resumed before it", nil),
] as [(String, NotStarted?)])
func aScheduledRunOfAJobChangedAfterStepOneStartsOnlyIfTheSchedulerWould(change: String, notStarted: NotStarted?) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let job = try fixture.store.loadJob(fixture.id)
        switch change {
        case "paused": _ = try fixture.store.pauseJob(fixture.id, now: utc("2026-12-08T10:00:10Z"))
        case "resumed at the fire time": _ = try fixture.store.resumeJob(fixture.id, now: fireTime.addingTimeInterval(0.5))
        case "resumed after it": _ = try fixture.store.resumeJob(fixture.id, now: utc("2026-12-08T10:00:10Z"))
        case "resumed after it, then paused":
            _ = try fixture.store.resumeJob(fixture.id, now: utc("2026-12-08T10:00:10Z"))
            _ = try fixture.store.pauseJob(fixture.id, now: utc("2026-12-08T10:00:20Z"))
        default: _ = try fixture.store.resumeJob(fixture.id, now: fireTime.addingTimeInterval(-0.5))
        }

        let report = try fixture.runner().start(job, trigger: .scheduled(for: fireTime)) { _ in }
        if let notStarted {
            #expect(report == .notStarted(notStarted))
            #expect(try fixture.store.runIDs(of: fixture.id) == [])
            #expect(!fixture.agentStarted)
        } else {
            #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
        }
    }
}

/// The scheduler never finds a fire time due that is at or before the moment the job was armed. A run for such a
/// time, typed with `--scheduled-for`, stops before it claims anything, and a dry run says the same.
@Test(arguments: ["2026-12-08T10:00:00Z", "2026-12-08T10:00:10Z"])
func aScheduledRunForATimeAtOrBeforeItsJobWasArmedDoesNotStart(armedAt: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        _ = try fixture.store.resumeJob(fixture.id, now: utc(armedAt))
        let runner = try fixture.runner()
        #expect(try runner.dryRun(fixture.id, trigger: .scheduled(for: fireTime)) == .notStarted(.beforeArmedAt))
        #expect(try runner.run(fixture.id, trigger: .scheduled(for: fireTime)) { _ in Issue.record("the run started") } == .notStarted(.beforeArmedAt))
        #expect(try fixture.store.runIDs(of: fixture.id) == [])
        #expect(!FileManager.default.fileExists(atPath: fixture.store.runsFolder(of: fixture.id).path), "the run claimed a folder")
        #expect(!fixture.agentStarted)
    }
}

/// A person who starts a run by hand decides for themselves.
@Test func aManualRunStartsWhateverTheRunsBeforeItWere() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        try manualRun(fixture, from: "2026-12-08T09:59:30Z", to: "2026-12-08T10:00:20Z", blockedOnGitHub)
        let report = try fixture.runner().run(fixture.id, trigger: .manual)
        #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
    }
}
