import Foundation
@testable import JugiCore
import Testing

/// Another run of the job, with `second` and `suffix` as its id, that started and ended in that second. A nil outcome
/// leaves a claim without `run.json`.
private func otherRun(_ fixture: RunFixture, _ second: String, _ suffix: String, outcome: Outcome?) throws -> RunID {
    let id = try #require(RunID("20261208T\(second)Z-\(suffix)"))
    #expect(try fixture.store.claimRun(id, of: fixture.id) == .claimed)
    guard let outcome else { return id }
    let at = utc("2026-12-08T\(second.prefix(2)):\(second.dropFirst(2).prefix(2)):\(second.suffix(2))Z")
    try fixture.store.saveRun(Run(id: id, jobID: fixture.id, trigger: .manual, startedAt: at, ending: .init(at: at, outcome: outcome), agent: .claude))
    return id
}

private let blocked = Outcome.blocked(Block(reason: .precheck, on: "gh auth status", detail: "gh: not logged in"))
private let succeeded = Outcome.succeeded(summary: "Summarized 3 pull requests.")

/// Expects the run's id to sort after the `earlier` runs, its first claim to be gone, and the job's status to come from
/// the run.
private func expectSortedAfter(_ earlier: [RunID], _ report: RunReport, blocks: Bool, _ fixture: RunFixture) throws {
    guard case .recorded(let run) = report else {
        Issue.record("expected a run, got \(report)")
        return
    }
    #expect(try fixture.store.runIDs(of: fixture.id) == earlier + [run.id])
    switch try fixture.status() {
    case .needsAttention(run.id, _, _) where blocks: break
    case .idle(let last?, _) where !blocks && last.runID == run.id: break
    case let status: Issue.record("expected the status to come from the later run \(run.id), got \(status)")
    }
}

/// Status takes the run whose id sorts last as the newest, and a manual run id is the second of its claim and a random
/// suffix. A run that starts after another run in the same second must sort after it, whichever way the suffixes
/// sort. Otherwise a block of the later run is lost, or the block of the earlier one outlives the run that followed it.
@Test(arguments: [(succeeded, true), (blocked, false)])
func aRunInTheSecondOfAnEarlierRunSortsAfterIt(earlier: Outcome, blocks: Bool) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: blocks ? Fake.loggedOut : Fake.loggedIn)
        let before = try otherRun(fixture, "100030", "zzzz", outcome: earlier)
        let clock = TestClock(utc("2026-12-08T10:00:30Z").addingTimeInterval(0.5))

        let report = try clock.runner(fixture).run(fixture.id, trigger: .manual)
        try expectSortedAfter([before], report, blocks: blocks, fixture)
        #expect(clock.waited == 0.5)
        #expect(clock.lockHeld)
    }
}

/// A run that does not count can sort after one that does, such as a run skipped while the other held the lock. The
/// run must still sort after the one that counts.
@Test(arguments: [
    (succeeded, true, .skipped(.overlap)), (succeeded, true, nil), (blocked, false, .skipped(.overlap)), (blocked, false, nil),
] as [(Outcome, Bool, Outcome?)])
func aRunSortsAfterARunThatCountsBehindOneThatDoesNot(earlier: Outcome, blocks: Bool, last: Outcome?) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: blocks ? Fake.loggedOut : Fake.loggedIn)
        let counts = try otherRun(fixture, "100030", "zzzy", outcome: earlier)
        let doesNot = try otherRun(fixture, "100030", "zzzz", outcome: last)
        let clock = TestClock(utc("2026-12-08T10:00:30Z").addingTimeInterval(0.5))

        let report = try clock.runner(fixture).run(fixture.id, trigger: .manual)
        try expectSortedAfter([counts, doesNot], report, blocks: blocks, fixture)
        #expect(clock.waited == 0.5)
    }
}

/// A `run.json` that cannot be read may hold a run that counts once a person fixes it, so a run sorts after it too.
@Test func aRunSortsAfterARunWhoseRecordCannotBeRead() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let unreadable = try otherRun(fixture, "100030", "zzzz", outcome: nil)
        try Data("{".utf8).write(to: fixture.store.runFile(unreadable, of: fixture.id))
        let clock = TestClock(utc("2026-12-08T10:00:30Z").addingTimeInterval(0.5))
        var started: RunID?

        let report = try clock.runner(fixture).run(fixture.id, trigger: .manual) { started = $0.id }
        #expect(try fixture.outcome(of: report) == succeeded)
        #expect(try fixture.store.runIDs(of: fixture.id) == [unreadable, try #require(started)])
        #expect(clock.waited == 0.5)
    }
}

/// A run can stall between its claim and the job lock while another run claims in a later second and runs to its end.
/// The stalled run then runs after that run, so it must sort after it too.
@Test func aRunThatStalledBeforeTheLockSortsAfterTheRunThatRanMeanwhile() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: Fake.loggedOut)
        let meanwhile = try otherRun(fixture, "100031", "0000", outcome: succeeded)
        let clock = TestClock(utc("2026-12-08T10:00:30Z").addingTimeInterval(0.5))
        var runner = try clock.runner(fixture)
        // The clock reads 10:00:30.5 until the run has claimed, then a second more, as if the run stalled there.
        var stalled = false
        runner.now = {
            if !stalled, (try? fixture.store.runIDs(of: fixture.id).count) == 2 {
                stalled = true
                clock.now += 1
            }
            return clock.now
        }

        let report = try runner.run(fixture.id, trigger: .manual)
        #expect(stalled)
        try expectSortedAfter([meanwhile], report, blocks: true, fixture)
        #expect(clock.waited == 0.5)
    }
}

/// Only a run that counts toward status makes a run claim again. A run whose suffix sorts first, a skipped run, and a
/// claim that never started do not, and neither does a run in a second still ahead of the clock.
@Test(arguments: [
    ("100030", "0000", succeeded), ("100030", "zzzz", .skipped(.overlap)), ("100030", "zzzz", nil), ("100031", "0000", succeeded),
] as [(String, String, Outcome?)])
func aRunClaimsAgainOnlyToSortAfterARunThatCounts(second: String, suffix: String, outcome: Outcome?) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let other = try otherRun(fixture, second, suffix, outcome: outcome)
        let clock = TestClock(utc("2026-12-08T10:00:30Z").addingTimeInterval(0.5))
        var runner = try clock.runner(fixture)
        // Every run id in the runs folder each time the run reads its clock, which it does after its claim.
        var seen: Set<RunID> = []
        runner.now = {
            seen.formUnion((try? fixture.store.runIDs(of: fixture.id)) ?? [])
            return clock.now
        }
        var started: RunID?

        let report = try runner.run(fixture.id, trigger: .manual) { started = $0.id }
        #expect(try fixture.outcome(of: report) == succeeded)
        #expect(clock.waited == 0)
        #expect(seen == [other, try #require(started)])
        #expect(Set(try fixture.store.runIDs(of: fixture.id)) == [other, try #require(started)])
    }
}
