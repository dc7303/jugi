import Foundation
@testable import JugiCore
import Testing

/// A runner whose clock reads `start` and moves only when the runner waits. `waited` adds up the waits, and
/// `lockHeld` says whether the job lock was held during every wait.
final class TestClock {
    var now: Date
    var waited: TimeInterval = 0
    var lockHeld = true

    init(_ start: Date) {
        now = start
    }

    func runner(_ fixture: RunFixture) throws -> Runner {
        var runner = try fixture.runner()
        runner.now = { self.now }
        runner.sleep = { seconds in
            self.waited += seconds
            self.now += seconds
            self.lockHeld = self.lockHeld && ((try? fixture.store.lock(of: fixture.id).isHeld()) ?? false)
        }
        return runner
    }
}

/// Status ignores a run that ended in the second in which its job was armed. A run that a person starts right after
/// adding, pausing, or resuming the job, and that blocks at once, must still make the job wait for them.
@Test(arguments: ["added", "paused", "resumed"])
func aRunNeverStartsInTheSecondInWhichItsJobWasArmed(change: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: Fake.loggedOut)
        let clock = TestClock(utc("2026-12-08T10:00:30Z").addingTimeInterval(0.25))
        if change == "added" {
            let settings = try fixture.store.loadJob(fixture.id).settings
            try fixture.store.removeJob(fixture.id)
            _ = try fixture.store.addJob(fixture.id, settings: settings, prompt: RunFixture.prompt, now: clock.now, calendar: utcCalendar)
        } else {
            _ = try fixture.store.pauseJob(fixture.id, now: clock.now)
            if change == "resumed" { _ = try fixture.store.resumeJob(fixture.id, now: clock.now) }
        }

        let report = try clock.runner(fixture).run(fixture.id, trigger: .manual)
        guard case .recorded(let run) = report, case .blocked? = run.outcome else {
            Issue.record("expected a blocked run, got \(report)")
            return
        }
        #expect(run.startedAt == utc("2026-12-08T10:00:31Z"))
        #expect(clock.waited <= 1)
        #expect(clock.lockHeld)
        guard case .needsAttention(run.id, _, _) = try fixture.status() else {
            Issue.record("expected the job to need attention, got \(try fixture.status())")
            return
        }
    }
}

/// A signal that arrives while a run waits for the second after its job was armed ends the run as interrupted, and
/// the run starts nothing. It runs in a process of its own, because it signals itself.
@Test func aSignalDuringTheWaitForTheSecondAfterArmingInterruptsTheRun() async {
    await #expect(processExitsWith: .success) {
        try withTemporaryFolder { folder in
            let fixture = try RunFixture(in: folder, shell: ": > \(folder.path)/seen/shell")
            let clock = TestClock(utc("2026-12-08T10:00:30Z").addingTimeInterval(0.25))
            _ = try fixture.store.resumeJob(fixture.id, now: clock.now)
            var runner = try clock.runner(fixture)
            runner.stopsOnSignals = true
            let wait = runner.sleep
            var signalled = false
            runner.sleep = { seconds in
                if !signalled {
                    signalled = true
                    kill(getpid(), SIGTERM)
                }
                wait(seconds)
            }
            let report = try runner.run(fixture.id, trigger: .manual)
            guard signalled, case .recorded(let run) = report, run.outcome == Runner.interrupted,
                  try fixture.store.loadRun(run.id, of: fixture.id) == run else { exit(2) }
            guard run.startedAt == utc("2026-12-08T10:00:31Z") else { exit(3) }
            guard !FileManager.default.fileExists(atPath: fixture.seen.appending(component: "shell").path), !fixture.agentStarted else { exit(4) }
        }
    }
}

/// A person can pause, resume, or reschedule a job while a run of it is going. A block that the run records after that
/// must make the job wait for them, also when it comes in the second in which they did it, and also while the job stays
/// paused. A block that the run recorded before they did it does not count, as no run that ended before the job was
/// armed does, and it is still the job's last run.
@Test(
    arguments: ["paused", "resumed", "rescheduled", "paused after the run", "resumed after the run"],
    [Trigger.manual, .scheduled(for: utc("2026-12-08T10:00:00Z"))]
)
func aBlockCountsWhenItEndsAfterTheJobWasArmedAgain(change: String, trigger: Trigger) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: Fake.loggedOut)
        let clock = TestClock(utc("2026-12-08T10:00:30Z").addingTimeInterval(0.25))
        let arm = {
            if change == "rescheduled" {
                _ = try fixture.store.editJob(fixture.id, now: clock.now, calendar: utcCalendar) { $0.schedule = try CronSchedule("*/7 * * * *") }
            } else if change.hasPrefix("paused") {
                _ = try fixture.store.pauseJob(fixture.id, now: clock.now)
            } else {
                _ = try fixture.store.resumeJob(fixture.id, now: clock.now)
            }
        }

        let report = try clock.runner(fixture).run(fixture.id, trigger: trigger) { _ in
            if !change.hasSuffix("after the run") { try? arm() }
        }
        guard case .recorded(let run) = report, case .blocked(let block)? = run.outcome else {
            Issue.record("expected a blocked run, got \(report)")
            return
        }
        if change.hasSuffix("after the run") {
            try arm()
            #expect(run.endedAt == utc("2026-12-08T10:00:30Z"))
            let last = LastRun(runID: run.id, outcome: .blocked(block), endedAt: utc("2026-12-08T10:00:30Z"))
            #expect(try fixture.status() == (change == "paused after the run"
                ? .paused(last: last) : .idle(last: last, nextFire: utc("2026-12-08T11:00:00Z"))))
        } else {
            #expect(try fixture.store.loadJob(fixture.id).armedAt == utc("2026-12-08T10:00:30Z"))
            #expect(run.endedAt == utc("2026-12-08T10:00:31Z"))
            #expect(clock.waited <= 1)
            #expect(clock.lockHeld)
            guard case .needsAttention(run.id, _, _) = try fixture.status() else {
                Issue.record("expected the job to need attention, got \(try fixture.status())")
                return
            }
        }
    }
}

/// Only a block must count after a person resumes or reschedules the job, so a run that ends another way does not wait.
/// When it ends in the second in which they did it, status does not count it, as it does not count a run that ended
/// before, and the fire time in the next second runs.
@Test(arguments: [
    (Fake.succeeds, Outcome.succeeded(summary: "Summarized 3 pull requests.")),
    ("exit 1", .failed(exitCode: 1, message: "claude exited with code 1 without a result.")),
])
func aRunThatDoesNotBlockEndsInTheSecondInWhichItsJobWasArmedAgain(agent: String, outcome: Outcome) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, agent: agent)
        let clock = TestClock(utc("2026-12-08T10:00:59Z").addingTimeInterval(0.25))

        let report = try clock.runner(fixture).run(fixture.id, trigger: .manual) { _ in
            _ = try? fixture.store.editJob(fixture.id, now: clock.now, calendar: utcCalendar) { $0.schedule = try CronSchedule("* * * * *") }
        }
        #expect(try fixture.outcome(of: report) == outcome)
        guard case .recorded(let run) = report else { return }
        #expect(try fixture.store.loadJob(fixture.id).armedAt == utc("2026-12-08T10:00:59Z"))
        #expect(run.endedAt == utc("2026-12-08T10:00:59Z"))
        #expect(clock.waited == 0)
        let last = LastRun(runID: run.id, outcome: outcome, endedAt: utc("2026-12-08T10:00:59Z"))
        #expect(try fixture.status() == .idle(last: last, nextFire: utc("2026-12-08T10:01:00Z")))

        clock.now = utc("2026-12-08T10:01:00Z").addingTimeInterval(0.1)
        let next = try clock.runner(fixture).run(fixture.id, trigger: .scheduled(for: utc("2026-12-08T10:01:00Z")))
        #expect(try fixture.outcome(of: next) == outcome)
    }
}

/// The run reads the job again at its end. When `job.json` is gone or cannot be read then, the run uses the job it read
/// when it took the lock, so it still records its block, and the job waits for a person once the file is back.
@Test(arguments: ["removed", "unreadable"])
func aRunRecordsItsBlockWhenItsJobFileIsGoneOrUnreadableAtTheEnd(change: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: Fake.loggedOut)
        let clock = TestClock(utc("2026-12-08T10:00:30Z").addingTimeInterval(0.25))
        let file = fixture.store.jobFile(fixture.id)
        let saved = try Data(contentsOf: file)

        let report = try clock.runner(fixture).run(fixture.id, trigger: .manual) { _ in
            if change == "removed" { try? FileManager.default.removeItem(at: file) } else { try? Data("{".utf8).write(to: file) }
        }
        guard case .recorded(let run) = report, case .blocked? = run.outcome else {
            Issue.record("expected a blocked run, got \(report)")
            return
        }
        #expect(try fixture.store.loadRun(run.id, of: fixture.id) == run)
        #expect(clock.waited == 0)
        try saved.write(to: file)
        guard case .needsAttention(run.id, _, _) = try fixture.status() else {
            Issue.record("expected the job to need attention, got \(try fixture.status())")
            return
        }
    }
}

/// A clock more than a second behind `armedAt`, such as one set back by hand, makes no run wait.
@Test func aRunDoesNotWaitForAnArmedAtMoreThanASecondAhead() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        _ = try fixture.store.resumeJob(fixture.id, now: utc("2026-12-08T10:00:30Z"))
        let clock = TestClock(utc("2026-12-08T10:00:28Z").addingTimeInterval(0.5))

        let report = try clock.runner(fixture).run(fixture.id, trigger: .manual)
        #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
        #expect(clock.waited == 0)
    }
}
