import Foundation
import JugiCore
import Testing

private let documentedJob = """
    {
      "schemaVersion": 1,
      "id": "daily-report",
      "name": "Daily report",
      "enabled": true,
      "schedule": "0 10 * * 1-5",
      "agent": "claude",
      "model": null,
      "effort": null,
      "cwd": "/path/to/project",
      "env": {},
      "permission": null,
      "extraArgs": [],
      "precheck": null,
      "timeoutMinutes": 60,
      "catchUpMinutes": 720,
      "historyDays": 30,
      "logDays": 7,
      "armedAt": "2026-12-08T09:00:00Z"
    }
    """

private let documentedRun = """
    {
      "schemaVersion": 1,
      "id": "20261208T010000Z-s",
      "jobId": "daily-report",
      "trigger": "scheduled",
      "scheduledFor": "2026-12-08T01:00:00Z",
      "startedAt": "2026-12-08T01:00:04Z",
      "endedAt": "2026-12-08T01:03:10Z",
      "pid": null,
      "outcome": {"kind": "blocked", "reason": "authentication", "on": "GitHub CLI", "detail": "gh asked for gh auth login", "fix": null},
      "agent": "claude",
      "model": null,
      "effort": null,
      "sessionId": null,
      "costUSD": 0.0712,
      "tokens": {"input": 18, "cacheRead": 61022, "cacheWrite": 9841, "output": 734, "reasoning": null}
    }
    """

private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(text.utf8))
}

@Test func theDocumentedJobFileReadsAndWritesBackByteForByte() throws {
    let job = try decode(Job.self, documentedJob)
    #expect(job.id.rawValue == "daily-report")
    #expect(job.settings.schedule.expression == "0 10 * * 1-5")
    #expect(job.settings.agent == .claude)
    #expect(job.settings.model == nil)
    #expect(job.settings.timeoutMinutes == 60)
    #expect(job.armedAt == utc("2026-12-08T09:00:00Z"))
    #expect(job.json.serialized(expandedLevels: 1) == documentedJob)
}

/// A job written before `logDays` existed has no such key, as the jobs on a Mac that ran an older jugi, and keeps the
/// logs of its runs for 7 days. jugi writes the key from then on.
@Test func aJobFileWithoutLogDaysKeepsLogsForSevenDays() throws {
    let older = documentedJob.replacingOccurrences(of: "\n  \"logDays\": 7,", with: "")
    #expect(!older.contains("logDays"))
    #expect(try decode(Job.self, older).settings.logDays == 7)
    #expect(try decode(Job.self, older).json.serialized(expandedLevels: 1) == documentedJob)
    let three = documentedJob.replacingOccurrences(of: "\"logDays\": 7", with: "\"logDays\": 3")
    #expect(try decode(Job.self, three).settings.logDays == 3)
}

@Test func aCommandJobsFileAndRunRecordReadAndWriteBackByteForByte() throws {
    let commandJob = documentedJob.replacingOccurrences(of: #""agent": "claude""#, with: #""agent": "command""#)
    let job = try decode(Job.self, commandJob)
    #expect(job.settings.agent == .command)
    #expect(job.json.serialized(expandedLevels: 1) == commandJob)

    let run = Run(
        id: .manual(startedAt: utc("2026-12-08T01:00:00Z")), jobID: job.id, trigger: .manual, startedAt: utc("2026-12-08T01:00:00Z"),
        ending: Run.Ending(at: utc("2026-12-08T01:00:09Z"), outcome: .failed(exitCode: 2, message: "aws: the SSO session has expired")),
        agent: .command
    )
    let text = run.json.serialized(expandedLevels: 1)
    #expect(text.contains(#""agent": "command","#) && text.contains(#""model": null,"#) && text.contains(#""costUSD": null,"#))
    #expect(try decode(Run.self, text) == run)
}

/// A command job's file that names a model, as a hand edit could, is refused as `jugi add` refuses it.
@Test func aCommandJobsFileWithAModelIsRefused() {
    let text = documentedJob
        .replacingOccurrences(of: #""agent": "claude""#, with: #""agent": "command""#)
        .replacingOccurrences(of: #""model": null"#, with: #""model": "haiku""#)
    #expect(throws: JugiError.invalidSetting(field: "model", problem: "A command job runs no agent, so it takes no model.")) {
        try decode(Job.self, text)
    }
}

@Test func theDocumentedRunFileReadsAndWritesBackByteForByte() throws {
    let run = try decode(Run.self, documentedRun)
    #expect(run.trigger == .scheduled(for: utc("2026-12-08T01:00:00Z")))
    #expect(run.ending == Run.Ending(
        at: utc("2026-12-08T01:03:10Z"),
        outcome: .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login"))
    ))
    #expect(run.costUSD == 0.0712)
    #expect(run.tokens == TokenUsage(input: 18, cacheRead: 61022, cacheWrite: 9841, output: 734))
    #expect(run.json.serialized(expandedLevels: 1) == documentedRun)
}

@Test(arguments: [
    (Outcome.succeeded(summary: "Posted the report."), #"{"kind": "succeeded", "summary": "Posted the report."}"#),
    (.blocked(Block(reason: .precheck, on: "precheck", detail: "exit 1")), #"{"kind": "blocked", "reason": "precheck", "on": "precheck", "detail": "exit 1", "fix": null}"#),
    (.blocked(Block(reason: .authentication, on: "Codex", detail: "Not logged in.", fix: "Log in with codex login.")),
     #"{"kind": "blocked", "reason": "authentication", "on": "Codex", "detail": "Not logged in.", "fix": "Log in with codex login."}"#),
    (.failed(exitCode: 2, message: "crashed"), #"{"kind": "failed", "exitCode": 2, "message": "crashed"}"#),
    (.failed(exitCode: nil, message: "interrupted"), #"{"kind": "failed", "exitCode": null, "message": "interrupted"}"#),
    (.timedOut, #"{"kind": "timedOut"}"#),
    (.skipped(.overlap), #"{"kind": "skipped", "reason": "overlap"}"#),
])
func eachOutcomeHasItsJSONForm(outcome: Outcome, json: String) throws {
    #expect(outcome.json.serialized(expandedLevels: 0) == json)
    #expect(try decode(Outcome.self, json) == outcome)
}

/// jugi list --json and jugi show --json give the last run of a paused job as they give that of an idle one.
@Test func aPausedStatusHasItsLastRunAsAnIdleOneDoes() {
    let last = LastRun(runID: .scheduled(for: utc("2026-12-08T10:00:00Z")), outcome: .timedOut, endedAt: utc("2026-12-08T11:00:00Z"))
    let lastRun = #"{"id": "20261208T100000Z-s", "endedAt": "2026-12-08T11:00:00Z", "outcome": {"kind": "timedOut"}}"#
    #expect(JobStatus.paused(last: last).json.serialized(expandedLevels: 0) == #"{"kind": "paused", "lastRun": \#(lastRun)}"#)
    #expect(JobStatus.paused(last: nil).json.serialized(expandedLevels: 0) == #"{"kind": "paused", "lastRun": null}"#)
    #expect(JobStatus.idle(last: last, nextFire: nil).json.serialized(expandedLevels: 0) == #"{"kind": "idle", "nextFireAt": null, "lastRun": \#(lastRun)}"#)
}

/// A block on the agent's own login is on the agent's name, since its reason already says that it is a login. A
/// run.json written before says "Claude Code login" or "Codex login" there and reads as the agent's name, so every
/// reader prints old and new blocks alike. A block for another reason keeps the name it was written with.
@Test func aBlockOnTheAgentsOwnLoginIsOnTheAgentsNameAlsoInAnOlderRecord() throws {
    #expect(Agent.claude.adapter?.loginBlock(detail: "Not logged in.").on == "Claude Code")
    #expect(Agent.codex.adapter?.loginBlock(detail: "Not logged in.").on == "Codex")
    for (written, read) in [("Claude Code login", "Claude Code"), ("Codex login", "Codex")] {
        let json = #"{"kind": "blocked", "reason": "authentication", "on": "\#(written)", "detail": "Not logged in.", "fix": null}"#
        #expect(try decode(Outcome.self, json) == .blocked(Block(reason: .authentication, on: read, detail: "Not logged in.")))
    }
    let other = #"{"kind": "blocked", "reason": "permission", "on": "Codex login", "detail": "Denied.", "fix": null}"#
    #expect(try decode(Outcome.self, other) == .blocked(Block(reason: .permission, on: "Codex login", detail: "Denied.")))
}

@Test func anInProgressRunWritesNullsForItsEnding() throws {
    let run = Run(
        id: .manual(startedAt: utc("2026-12-08T01:00:00Z")), jobID: try JobID("daily-report"), trigger: .manual,
        startedAt: utc("2026-12-08T01:00:00Z"), pid: 4242, agent: .codex, model: "gpt-test", costUSD: 0.25
    )
    let text = run.json.serialized(expandedLevels: 1)
    #expect(text.contains(#""scheduledFor": null,"#))
    #expect(text.contains(#""endedAt": null,"#))
    #expect(text.contains(#""outcome": null,"#))
    #expect(text.contains(#""pid": 4242,"#))
    #expect(text.contains(#""costUSD": 0.25"#))
    #expect(try decode(Run.self, text) == run)
}

@Test func stringsAreEscaped() throws {
    var settings = JobSettings(name: "Quote \" slash \\ tab \t newline \n bell \u{7}", schedule: .hourly, cwd: "/path/to/project")
    settings.env = ["B": "2", "A": "1"]
    let job = Job(id: try JobID("escapes"), enabled: true, armedAt: utc("2026-12-08T09:00:00Z"), settings: settings)
    let text = job.json.serialized(expandedLevels: 1)
    #expect(text.contains(#""name": "Quote \" slash \\ tab \t newline \n bell \u0007","#))
    #expect(text.contains(#""env": {"A": "1", "B": "2"},"#))
    #expect(try decode(Job.self, text) == job)
}

@Test func aScheduledRunNeedsItsScheduledTime() {
    let text = documentedRun.replacingOccurrences(of: #""scheduledFor": "2026-12-08T01:00:00Z""#, with: #""scheduledFor": null"#)
    #expect(throws: DecodingError.self) { try decode(Run.self, text) }
}

@Test func anEndingNeedsBothItsTimeAndItsOutcome() {
    let text = documentedRun.replacingOccurrences(of: #""endedAt": "2026-12-08T01:03:10Z""#, with: #""endedAt": null"#)
    #expect(throws: DecodingError.self) { try decode(Run.self, text) }
}

@Test func anUnknownOutcomeKindIsRejected() {
    #expect(throws: DecodingError.self) { try decode(Outcome.self, #"{"kind": "exploded"}"#) }
}

@Test func runIDsSortByTime() {
    let fire = utc("2026-12-08T01:00:00Z")
    #expect(RunID.scheduled(for: fire).rawValue == "20261208T010000Z-s")
    #expect(RunID.scheduled(for: fire) == RunID.scheduled(for: fire))
    let manual = RunID.manual(startedAt: utc("2026-12-08T01:00:04Z"))
    #expect(manual.rawValue.wholeMatch(of: #/20261208T010004Z-[0-9a-z]{4}/#) != nil)
    #expect(RunID.scheduled(for: fire) < manual)
    #expect(manual < RunID.scheduled(for: utc("2026-12-08T01:01:00Z")))
    #expect(RunID(".lock") == nil)
    #expect(RunID(".20261208T010000Z-s.tmp") == nil)
}
