import Foundation
@testable import JugiCore
import Testing

/// A stop sends SIGTERM to the run's jugi run, which stops the command and records the run as interrupted, and returns
/// once the run has ended and let go of the job lock. The test starts jugi run in its own process group, as a shell
/// does, so a stop that signalled the group of the pid instead of the process would find no such group.
@Test func aStopEndsTheRunOfACommandJobAsInterruptedAndLeavesNothingRunning() throws {
    try withTemporaryFolder { folder in
        let fixture = try StopFixture(in: folder)
        let run = try fixture.startRun()
        defer { run.end() }
        let command = try fixture.pid(of: "command")

        guard case .stopped(let stopped) = try fixture.store.stopRun(of: fixture.id) else {
            Issue.record("the stop found no run going")
            return
        }
        #expect(stopped.outcome == Runner.interrupted)
        #expect(stopped.pid == run.pid)
        #expect(try fixture.store.loadRun(stopped.id, of: fixture.id) == stopped)
        #expect(try !fixture.store.lock(of: fixture.id).isHeld())
        #expect(processEnds(command), "the command \(command) is still running")
        #expect(run.wait() == RunExitCode.failedOrTimedOut.rawValue)
        #expect(try fixture.store.stopRun(of: fixture.id) == .notRunning)
    }
}

@Test func aStopDuringThePrecheckEndsTheRunTheSameWay() throws {
    try withTemporaryFolder { folder in
        let fixture = try StopFixture(in: folder, sleepingPrecheck: true)
        let run = try fixture.startRun(until: "precheck")
        defer { run.end() }
        let precheck = try fixture.pid(of: "precheck")

        guard case .stopped(let stopped) = try fixture.store.stopRun(of: fixture.id) else {
            Issue.record("the stop found no run going")
            return
        }
        #expect(stopped.outcome == Runner.interrupted)
        #expect(try !fixture.store.lock(of: fixture.id).isHeld())
        #expect(processEnds(precheck), "the precheck \(precheck) is still running")
        #expect(throws: (any Error).self) { try fixture.pid(of: "command") }
        #expect(run.wait() == RunExitCode.failedOrTimedOut.rawValue)
    }
}

/// A job that never ran, a run that ended, and a run that died without an ending leave nothing to stop, and an unknown
/// job is an error, as in every command.
@Test func aJobWithNoRunGoingHasNothingToStop() throws {
    try withTemporaryFolder { folder in
        let fixture = try StopFixture(in: folder)
        let store = fixture.store
        #expect(try store.stopRun(of: fixture.id) == .notRunning)

        let started = Date().wholeSeconds
        let ended = Run(
            id: .manual(startedAt: started), jobID: fixture.id, trigger: .manual, startedAt: started,
            ending: Run.Ending(at: started, outcome: .succeeded(summary: "Done.")), pid: getpid(), agent: .command
        )
        #expect(try store.claimRun(ended.id, of: fixture.id) == .claimed)
        try store.saveRun(ended)
        #expect(try store.stopRun(of: fixture.id) == .notRunning)

        var died = ended
        died.ending = nil
        try store.saveRun(died)
        #expect(try store.stopRun(of: fixture.id) == .notRunning)

        let unknown = try JobID("weekly-digest")
        #expect(throws: JugiError.jobNotFound(unknown)) { try store.stopRun(of: unknown) }
    }
}

/// The stopped run keeps the claim of its fire time, so catch-up does not run that time again, and the stop leaves the
/// job's schedule as it was, so its next fire time is due.
@Test func aStoppedScheduledRunIsNotRunAgainByCatchUpAndTheNextFireTimeRuns() throws {
    try withTemporaryFolder { folder in
        let fixture = try StopFixture(in: folder, addedAt: Date().addingTimeInterval(-3 * 3600))
        let schedule = try fixture.store.loadJob(fixture.id).settings.schedule
        let fire = try #require(schedule.latestFire(atOrBefore: Date().addingTimeInterval(-3600), in: utcCalendar))
        let run = try fixture.startRun("--scheduled-for", fire.ISO8601Format())
        defer { run.end() }

        guard case .stopped(let stopped) = try fixture.store.stopRun(of: fixture.id) else {
            Issue.record("the stop found no run going")
            return
        }
        #expect(stopped.id == .scheduled(for: fire))
        #expect(stopped.outcome == Runner.interrupted)
        let job = try fixture.store.loadJob(fixture.id)
        #expect(try fixture.store.fireDecision(for: job, now: fire.addingTimeInterval(60), calendar: utcCalendar) == .claimed(fire))
        let next = try #require(schedule.nextFire(after: Date(), in: utcCalendar))
        #expect(try fixture.store.fireDecision(for: job, now: next, calendar: utcCalendar) == .due(next))
    }
}

/// Installing Jugi.app again deletes the jugi that a run started from, and the run goes on. A stop still ends that run.
@Test func aStopEndsARunWhoseJugiWasDeletedAfterItStarted() throws {
    try withTemporaryFolder { folder in
        let app = folder.appending(component: "Jugi.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        var fixture = try StopFixture(in: folder)
        fixture.program = app.appending(component: "jugi")
        try FileManager.default.copyItem(at: BuiltJugi.built, to: fixture.program)
        // macOS ends a process whose new executable is deleted before the check of its first run is done.
        #expect(try fixture.jugi.run("--version").status == 0)
        let run = try fixture.startRun()
        defer { run.end() }
        try FileManager.default.removeItem(at: app)

        guard case .stopped(let stopped) = try fixture.store.stopRun(of: fixture.id) else {
            Issue.record("the stop found no run going")
            return
        }
        #expect(stopped.outcome == Runner.interrupted)
        #expect(run.wait() == RunExitCode.failedOrTimedOut.rawValue)
    }
}

struct HolderCase: CustomTestStringConvertible, Sendable {
    let testDescription: String
    /// Changes the record of the run that is going, which a jugi run wrote.
    var record: (@Sendable (inout Run) -> Void)?
}

/// The holder of the job lock gets SIGTERM only when it is the jugi run that the run's record names. Each case breaks one
/// part of that, and the process that holds the lock is left alone.
@Test(arguments: [
    HolderCase(testDescription: "a holder whose executable is not named jugi", record: nil),
    HolderCase(testDescription: "a record that names another process") { $0.pid = getpid() },
    HolderCase(testDescription: "a record of a run that started before the holder") { $0.startedAt.addTimeInterval(-3600) },
])
func aStopSignalsNothingButTheJugiRunThatTheRecordNames(_ test: HolderCase) throws {
    try withTemporaryFolder { folder in
        let fixture = try StopFixture(in: folder)
        let store = fixture.store
        let holder: pid_t
        let isRunning: () -> Bool
        let cleanUp: () -> Void
        if let change = test.record {
            let run = try fixture.startRun()
            holder = run.pid
            isRunning = { run.isRunning }
            cleanUp = run.end
            var record = try fixture.newestRun()
            change(&record)
            try store.saveRun(record)
        } else {
            try FileManager.default.createDirectory(at: store.runsFolder(of: fixture.id), withIntermediateDirectories: true)
            let other = try OtherProcess.holdingLock(on: store.lock(of: fixture.id).url)
            holder = other.pid
            isRunning = { other.isRunning }
            cleanUp = other.stop
            let started = Date().wholeSeconds
            let run = Run(id: .manual(startedAt: started), jobID: fixture.id, trigger: .manual, startedAt: started, pid: other.pid, agent: .command)
            #expect(try store.claimRun(run.id, of: fixture.id) == .claimed)
            try store.saveRun(run)
        }
        defer { cleanUp() }

        #expect(throws: StopError.notItsRun(fixture.id, holder: holder)) {
            try store.stopRun(of: fixture.id, settle: .milliseconds(300), patience: .seconds(5))
        }
        #expect(isRunning())
        #expect(try store.lock(of: fixture.id).isHeld())
    }
}

/// A stop that runs out of patience says so, and it sends nothing more, so the run still ends as jugi run records it.
@Test func aStopThatRunsOutOfPatienceSaysSoAndTheRunStillEndsAsInterrupted() throws {
    try withTemporaryFolder { folder in
        let fixture = try StopFixture(in: folder)
        let run = try fixture.startRun()
        defer { run.end() }

        #expect(throws: StopError.stillRunning(fixture.id, waited: .zero)) {
            try fixture.store.stopRun(of: fixture.id, settle: .seconds(3), patience: .zero)
        }
        #expect(run.wait() == RunExitCode.failedOrTimedOut.rawValue)
        #expect(try fixture.newestRun().outcome == Runner.interrupted)
    }
}
