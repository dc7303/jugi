import Foundation
import JugiCore
import Testing

private let start = utc("2026-12-08T09:00:00Z")
private func at(_ minute: Int) -> Date { start.addingTimeInterval(Double(minute) * 60) }
private let now = at(100)
private let nextHour = at(120)

private let jobID = try! JobID("daily-report")
private let gitHubLogin = Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login")

private func run(_ startMinute: Int, ended endMinute: Int? = nil, _ outcome: Outcome? = nil) -> Run {
    Run(
        id: RunID(String(format: "20261208T%02d%02d00Z-t", 9 + startMinute / 60, startMinute % 60))!,
        jobID: jobID,
        trigger: .manual,
        startedAt: at(startMinute),
        ending: outcome.map { Run.Ending(at: at(endMinute ?? startMinute), outcome: $0) },
        agent: .claude
    )
}

/// An unfinished run ended as failed with no exit code, as of when it started.
private func last(_ run: Run) -> LastRun {
    let interrupted = Outcome.failed(exitCode: nil, message: "the run stopped without recording an outcome")
    return LastRun(runID: run.id, outcome: run.outcome ?? interrupted, endedAt: run.endedAt ?? run.startedAt)
}

struct StatusCase: CustomTestStringConvertible, Sendable {
    let name: String
    var enabled = true
    var armedMinute = 0
    var lockHeld = false
    /// Newest first.
    let runs: [Run]
    let expected: JobStatus

    var testDescription: String { name }
}

private let blockedRun = run(60, ended: 70, .blocked(gitHubLogin))
private let succeededRun = run(80, ended: 85, .succeeded(summary: "Posted the report."))
private let inProgressRun = run(90)
private let overlapRun = run(95, .skipped(.overlap))

private let cases: [StatusCase] = [
    StatusCase(name: "a job with no runs is idle", runs: [], expected: .idle(last: nil, nextFire: nextHour)),
    StatusCase(name: "a disabled job is paused", enabled: false, runs: [], expected: .paused(last: nil)),
    StatusCase(name: "an unfinished newest run with the lock held is running", lockHeld: true, runs: [inProgressRun, succeededRun],
               expected: .running(inProgressRun)),
    StatusCase(name: "running wins over paused", enabled: false, lockHeld: true, runs: [inProgressRun], expected: .running(inProgressRun)),
    StatusCase(name: "a succeeded run is the last outcome", runs: [succeededRun], expected: .idle(last: last(succeededRun), nextFire: nextHour)),
    StatusCase(name: "a blocked run needs attention", runs: [blockedRun],
               expected: .needsAttention(runID: blockedRun.id, block: gitHubLogin, endedAt: at(70))),
    StatusCase(name: "a blocked run of a paused job needs attention", enabled: false, runs: [blockedRun],
               expected: .needsAttention(runID: blockedRun.id, block: gitHubLogin, endedAt: at(70))),
    StatusCase(name: "a paused job shows its last run", enabled: false, runs: [succeededRun], expected: .paused(last: last(succeededRun))),
    StatusCase(name: "a newer success clears the block of a paused job", enabled: false, runs: [succeededRun, blockedRun],
               expected: .paused(last: last(succeededRun))),
    StatusCase(name: "a block that ended before a paused job was armed does not count and is still its last run", enabled: false,
               armedMinute: 75, runs: [blockedRun], expected: .paused(last: last(blockedRun))),
    StatusCase(name: "a newer success clears a block", runs: [succeededRun, blockedRun],
               expected: .idle(last: last(succeededRun), nextFire: nextHour)),
    StatusCase(name: "a skipped run does not count", runs: [overlapRun, blockedRun],
               expected: .needsAttention(runID: blockedRun.id, block: gitHubLogin, endedAt: at(70))),
    StatusCase(name: "an overlap record does not hide the run that holds the lock", lockHeld: true, runs: [overlapRun, inProgressRun],
               expected: .running(inProgressRun)),
    StatusCase(name: "an unfinished run with the lock free was interrupted and ended when it started", runs: [inProgressRun, blockedRun],
               expected: .idle(last: last(inProgressRun), nextFire: nextHour)),
    StatusCase(name: "with the lock free, an overlap record does not make an unfinished run look alive", runs: [overlapRun, inProgressRun],
               expected: .idle(last: last(inProgressRun), nextFire: nextHour)),
    StatusCase(name: "the lock held before a run writes its record keeps the last outcome", lockHeld: true, runs: [succeededRun],
               expected: .idle(last: last(succeededRun), nextFire: nextHour)),
    StatusCase(name: "a block that ended before armedAt does not count and is still the last run", armedMinute: 75, runs: [blockedRun],
               expected: .idle(last: last(blockedRun), nextFire: nextHour)),
    StatusCase(name: "a block that ended after armedAt counts even when it started before", armedMinute: 65, runs: [blockedRun],
               expected: .needsAttention(runID: blockedRun.id, block: gitHubLogin, endedAt: at(70))),
    StatusCase(name: "an interrupted run that started before armedAt does not count and is still the last run", armedMinute: 95,
               runs: [inProgressRun], expected: .idle(last: last(inProgressRun), nextFire: nextHour)),
    StatusCase(name: "a run that ended before armedAt but started after it, as after the clock was set back, gives way to an older run that counts",
               armedMinute: 75, runs: [run(80, ended: 74, .succeeded(summary: "Posted the report.")), run(72, ended: 78, .timedOut)],
               expected: .idle(last: last(run(72, ended: 78, .timedOut)), nextFire: nextHour)),
    StatusCase(name: "a failure is the last outcome", runs: [run(80, ended: 81, .failed(exitCode: 1, message: "crashed")), blockedRun],
               expected: .idle(last: last(run(80, ended: 81, .failed(exitCode: 1, message: "crashed"))), nextFire: nextHour)),
    StatusCase(name: "a time-out is the last outcome", runs: [run(80, ended: 140, .timedOut)],
               expected: .idle(last: last(run(80, ended: 140, .timedOut)), nextFire: nextHour)),
]

@Test func aRunThatEndedExactlyAtArmedAtDoesNotCountAndOneThatEndedASecondLaterDoes() {
    let settings = JobSettings(name: "Daily report", schedule: .hourly, cwd: "/tmp")
    func status(armedAt: Date) -> JobStatus {
        let job = Job(id: jobID, enabled: true, armedAt: armedAt, settings: settings)
        return JobStatus(job: job, runs: [blockedRun], lockHeld: false, now: now, calendar: utcCalendar)
    }
    #expect(status(armedAt: at(70)) == .idle(last: last(blockedRun), nextFire: nextHour))
    #expect(status(armedAt: at(70).addingTimeInterval(-1)) == .needsAttention(runID: blockedRun.id, block: gitHubLogin, endedAt: at(70)))
}

@Test(arguments: cases)
func status(_ test: StatusCase) throws {
    let settings = JobSettings(name: "Daily report", schedule: .hourly, cwd: "/tmp")
    let job = Job(id: jobID, enabled: test.enabled, armedAt: at(test.armedMinute), settings: settings)
    let status = JobStatus(job: job, runs: test.runs, lockHeld: test.lockHeld, now: now, calendar: utcCalendar)
    #expect(status == test.expected)
}
