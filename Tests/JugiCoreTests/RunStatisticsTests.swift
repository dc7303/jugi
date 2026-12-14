import Foundation
import JugiCore
import Testing

private let jobID = try! JobID("daily-report")
private let start = utc("2026-12-08T00:00:00Z")

private func folder(
    _ hour: Int, _ outcome: Outcome?, seconds: Int? = 60, agentStarted: Bool = true, tokens: TokenUsage? = nil,
    costUSD: Double? = nil, bytes: Int = 16_384, agent: Agent = .claude
) -> RunStatistics.Folder {
    let startedAt = start.addingTimeInterval(Double(hour) * 3600)
    let id = RunID.scheduled(for: startedAt)
    let ending = seconds.flatMap { seconds in outcome.map { Run.Ending(at: startedAt.addingTimeInterval(Double(seconds)), outcome: $0) } }
    let run = Run(
        id: id, jobID: jobID, trigger: .scheduled(for: startedAt), startedAt: startedAt, ending: ending, agent: agent,
        costUSD: costUSD, tokens: tokens
    )
    return RunStatistics.Folder(id: id, run: run, agentStarted: agentStarted, bytes: bytes)
}

private func id(_ hour: Int) -> RunID {
    .scheduled(for: start.addingTimeInterval(Double(hour) * 3600))
}

private func claim(_ hour: Int, bytes: Int = 0) -> RunStatistics.Folder {
    RunStatistics.Folder(id: id(hour), run: nil, agentStarted: false, bytes: bytes)
}

private func tokens(_ total: Int, reasoning: Int? = nil) -> TokenUsage {
    TokenUsage(input: total - 100, cacheRead: 40, cacheWrite: 50, output: 10, reasoning: reasoning)
}

private let done = Outcome.succeeded(summary: "Posted the report.")
private let blockedByPrecheck = Outcome.blocked(Block(reason: .precheck, on: "test -f ready", detail: "exited with code 1"))

@Test func eachRunCountsByItsOutcomeAndAClaimCountsOnlyItsDisk() {
    let statistics = RunStatistics(folders: [
        folder(0, done), folder(1, done), folder(2, blockedByPrecheck, agentStarted: false),
        folder(3, .failed(exitCode: 2, message: "crashed")), folder(4, .timedOut), folder(5, .skipped(.overlap), seconds: 0, agentStarted: false),
        claim(6, bytes: 4096),
    ], going: nil)
    #expect(statistics.runs == 6)
    #expect(statistics.outcomes == RunStatistics.Outcomes(succeeded: 2, blocked: 1, failed: 1, timedOut: 1, skipped: 1, running: 0))
    #expect(statistics.disk?.runs == 7)
    #expect(statistics.diskTotal == 6 * 16_384 + 4096)
}

@Test(arguments: [
    (id(2), RunStatistics.Outcomes(succeeded: 1, failed: 1, skipped: 1, running: 1)),
    (nil, RunStatistics.Outcomes(succeeded: 1, failed: 2, skipped: 1, running: 0)),
    (id(1), RunStatistics.Outcomes(succeeded: 1, failed: 2, skipped: 1, running: 0)),
])
func aRunWithoutAnEndingIsRunningOnlyWhileItIsGoing(going: RunID?, outcomes: RunStatistics.Outcomes) {
    let statistics = RunStatistics(folders: [
        folder(0, nil, seconds: nil), folder(1, done), folder(2, nil, seconds: nil), folder(3, .skipped(.overlap), seconds: 0, agentStarted: false),
    ], going: going)
    #expect(statistics.outcomes == outcomes)
}

@Test func timesCountOnlyTheRunsWhoseAgentStartedAndEnded() {
    let statistics = RunStatistics(folders: [
        folder(0, done, seconds: 60), folder(1, blockedByPrecheck, seconds: 1, agentStarted: false), folder(2, .timedOut, seconds: 900),
        folder(3, .skipped(.overlap), seconds: 0, agentStarted: false), folder(4, done, seconds: 120), folder(5, nil, seconds: nil),
    ], going: id(5))
    #expect(statistics.seconds == RunStatistics.Spread(runs: 3, typical: 120, most: 900, mostRun: id(2)))
}

@Test func theTypicalValueOfAnEvenCountIsBetweenTheMiddleTwo() {
    let statistics = RunStatistics(folders: [folder(0, done, seconds: 60), folder(1, done, seconds: 125)], going: nil)
    #expect(statistics.seconds?.typical == 92)
    #expect(statistics.seconds?.most == 125)
}

@Test func tokensAndCostCountOnlyTheRunsThatReportedThem() {
    let statistics = RunStatistics(folders: [
        folder(0, done, tokens: tokens(20_000), costUSD: 0.02),
        folder(1, done, tokens: nil, costUSD: 0.03),
        folder(2, blockedByPrecheck, agentStarted: false),
        folder(3, .skipped(.overlap), seconds: 0, agentStarted: false),
        folder(4, done, tokens: tokens(90_000), costUSD: 0.09),
        folder(5, done, tokens: tokens(30_000), costUSD: 0.01),
    ], going: nil)
    #expect(statistics.tokens == RunStatistics.Spread(runs: 3, typical: 30_000, most: 90_000, mostRun: id(4)))
    #expect(statistics.tokenTotal == TokenUsage(input: 139_700, cacheRead: 120, cacheWrite: 150, output: 30))
    #expect(statistics.tokenTotal?.total == 140_000)
    #expect(statistics.unreportedTokens == 1)
    #expect(statistics.cost?.runs == 4)
    #expect(statistics.cost?.typical == 0.025)
    #expect(statistics.cost?.most == 0.09)
    #expect(statistics.costTotal == 0.15)
}

@Test func costsAddUpToTheDecimalSum() {
    let statistics = RunStatistics(folders: [folder(0, done, costUSD: 0.4), folder(1, done, costUSD: 0.08)], going: nil)
    #expect(statistics.costTotal == 0.48)
}

/// The 43,200 runs that a job that runs every minute keeps at the default History.
@Test func theCostsOfAMonthOfRunsEveryMinuteAddUpToTheDecimalSum() {
    let folders = (0..<43_200).map { folder($0, done, costUSD: Double($0 % 9 + 1) / 100) }
    #expect(RunStatistics(folders: folders, going: nil).costTotal == 2160)
}

@Test func theTypicalCostOfAnEvenCountIsTheDecimalBetweenTheMiddleTwo() {
    let statistics = RunStatistics(folders: [folder(0, done, costUSD: 0.1), folder(1, done, costUSD: 0.2)], going: nil)
    #expect(statistics.cost?.typical == 0.15)
}

@Test func theRunsThatReportedNoTokensAreEveryRunWhoseAgentStartedButTheGoingOne() {
    let statistics = RunStatistics(folders: [
        folder(0, done, tokens: tokens(20_000)), folder(1, done), folder(2, nil, seconds: nil),
        folder(3, nil, seconds: nil, agentStarted: false), folder(4, nil, seconds: nil),
    ], going: id(4))
    #expect(statistics.unreportedTokens == 2)
}

/// A command has no agent to report tokens, so its runs count by outcome and time, and never as runs that reported none.
@Test func aCommandJobsRunsCountWithoutTokensOrCost() {
    let statistics = RunStatistics(folders: [
        folder(0, done, agent: .command), folder(1, .failed(exitCode: 1, message: "aws: token expired"), seconds: 5, agent: .command),
        folder(2, blockedByPrecheck, agentStarted: false, agent: .command),
    ], going: nil)
    #expect(statistics.outcomes == RunStatistics.Outcomes(succeeded: 1, blocked: 1, failed: 1))
    #expect(statistics.seconds == RunStatistics.Spread(runs: 2, typical: 32, most: 60, mostRun: id(0)))
    #expect(statistics.unreportedTokens == 0)
    #expect(statistics.tokens == nil && statistics.tokenTotal == nil && statistics.cost == nil && statistics.costTotal == nil)
}

@Test func aJobWhoseRunsReportedNoTokensHasNone() {
    let codex = RunStatistics(folders: [folder(0, done), folder(1, done)], going: nil)
    #expect(codex.tokens == nil && codex.tokenTotal == nil && codex.unreportedTokens == 2)
    #expect(codex.cost == nil && codex.costTotal == nil)
    let empty = RunStatistics(folders: [], going: nil)
    #expect(empty.runs == 0 && empty.seconds == nil && empty.tokens == nil && empty.cost == nil && empty.disk == nil)
    #expect(empty.diskTotal == 0)
}

@Test func theDiskCountsEveryFolderAndNamesTheLargest() {
    let statistics = RunStatistics(folders: [
        folder(0, done, bytes: 12_288), folder(1, done, bytes: 40_960), claim(2), folder(3, done, bytes: 16_384),
    ], going: nil)
    #expect(statistics.disk == RunStatistics.Spread(runs: 4, typical: 14_336, most: 40_960, mostRun: id(1)))
    #expect(statistics.diskTotal == 69_632)
}

@Test(arguments: [[1, 2, 3], [3, 2, 1], [2, 3, 1]])
func theLargestValueNamesTheNewestRunThatHasIt(hours: [Int]) {
    let statistics = RunStatistics(folders: hours.map { folder($0, done, seconds: $0 == 2 ? 60 : 900) }, going: nil)
    #expect(statistics.seconds?.most == 900)
    #expect(statistics.seconds?.mostRun == id(3))
}

@Test func aRunIsInAWindowByTheTimeInItsID() {
    let time = utc("2026-12-08T10:00:00Z")
    #expect(RunID.scheduled(for: time).isAtOrAfter(time))
    #expect(RunID.manual(startedAt: time).isAtOrAfter(time))
    #expect(!RunID.scheduled(for: time).isAtOrAfter(time.addingTimeInterval(1)))
    #expect(RunID.scheduled(for: time.addingTimeInterval(1)).isAtOrAfter(time))
    #expect(RunID.scheduled(for: time).isAtOrAfter(time.addingTimeInterval(-0.5)))
}
