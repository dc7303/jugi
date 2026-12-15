import Foundation
@testable import JugiCore
import JugiMenuCore
import Testing

private let newYork = calendar("America/New_York")

private func local(_ text: String) -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = newYork.timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.date(from: text.count == 16 ? text + ":00" : text)!
}

private let now = local("2026-12-09 10:00")
private let runID = RunID("20261209T143000Z-s")!
private let olderRunID = RunID("20261208T143000Z-s")!
private let gitHubLogin = Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login.")

private func entry(
    _ id: String, name: String? = nil, enabled: Bool = true, _ status: JobStatus, notSkipped: RunID? = nil, withSession: RunID? = nil
) -> JobEntry {
    let settings = JobSettings(name: name ?? id, schedule: .hourly, cwd: "/tmp")
    let job = Job(id: try! JobID(id), enabled: enabled, armedAt: local("2026-12-01 00:00"), settings: settings)
    return JobEntry(job: job, status: status, newestRunNotSkipped: notSkipped, newestRunWithSession: withSession)
}

private func running(since start: Date) -> JobStatus {
    .running(Run(id: runID, jobID: try! JobID("job"), trigger: .manual, startedAt: start, agent: .claude))
}

private func lastRun(_ outcome: Outcome) -> LastRun {
    LastRun(runID: olderRunID, outcome: outcome, endedAt: local("2026-12-08 09:30"))
}

private func idle(next: Date? = local("2026-12-09 11:00"), last outcome: Outcome? = nil) -> JobStatus {
    .idle(last: outcome.map(lastRun), nextFire: next)
}

extension JobStatus {
    /// A paused job that has not run.
    fileprivate static let paused = JobStatus.paused(last: nil)
}

private func attention(_ block: Block = gitHubLogin, endedAt: Date = local("2026-12-09 09:41")) -> JobStatus {
    .needsAttention(runID: runID, block: block, endedAt: endedAt)
}

private let home = Store(home: URL(filePath: "/Users/someone/.jugi", directoryHint: .isDirectory))
private let userHome = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
private let tickLog = "/Users/someone/.jugi/scheduler/tick.log"

/// What `jugi scheduler status` finds when the files give `health` and launchd says `launchd`.
private func scheduler(_ health: SchedulerHealth, _ launchd: LaunchdState = .loaded(lastEnd: .exited(0))) -> SchedulerReport {
    let check = SchedulerCheck(
        label: "io.github.dc7303.jugi.tick", file: "/Users/someone/Library/LaunchAgents/io.github.dc7303.jugi.tick.plist",
        health: health, launchd: launchd, program: "/opt/jugi/bin/jugi", heartbeat: nil
    )
    return SchedulerReport(check: check, findings: check.findings(store: home, userHome: userHome, now: now, calendar: newYork, command: "scheduler status"))
}

private let working = scheduler(.ok)

private func snapshot(
    _ entries: [JobEntry], problems: [String] = [], scheduler: SchedulerReport? = working, boxes: [JobID: BoxChoice] = [:],
    stopping: Set<JobID> = []
) -> Snapshot {
    makeSnapshot(
        MenuState(entries: entries, problems: problems, scheduler: scheduler, terminals: terminalOnly), now: now, calendar: newYork, boxes: boxes,
        stopping: stopping
    )
}

/// The job of `entry` as after a pause or a resume that came after its last run, which moves `armedAt` past that run.
private func armedAfterItsLastRun(_ entry: JobEntry) -> JobEntry {
    var entry = entry
    entry.job.armedAt = local("2026-12-09 09:00")
    return entry
}

private let crashed = Outcome.failed(exitCode: 1, message: "crashed")

private let off = scheduler(.off, .notLoaded)
private let broken = scheduler(.broken([.heartbeatStale(last: nil)]))
private let diskFull = scheduler(.ok, .loaded(lastEnd: .exited(Tick.diskFullExitCode)))

struct LookCase: CustomTestStringConvertible, Sendable {
    let name: String
    let entries: [JobEntry]
    var problems: [String] = []
    var scheduler: SchedulerReport? = working
    let expected: IconLook

    var testDescription: String { name }
}

private let lookCases: [LookCase] = [
    LookCase(name: "idle and paused jobs with working automatic runs look normal",
             entries: [entry("a", idle()), entry("b", enabled: false, .paused)], expected: .normal),
    LookCase(name: "a running job looks running", entries: [entry("a", idle()), entry("b", running(since: now))], expected: .running),
    LookCase(name: "a job that needs attention wins over a running one",
             entries: [entry("a", running(since: now)), entry("b", attention())], expected: .attention),
    LookCase(name: "a last run that failed needs the person", entries: [entry("a", idle(last: crashed))], expected: .attention),
    LookCase(name: "a last run that timed out needs the person", entries: [entry("a", idle(last: .timedOut))], expected: .attention),
    LookCase(name: "a last run that failed wins over a running job",
             entries: [entry("a", running(since: now)), entry("b", idle(last: crashed))], expected: .attention),
    LookCase(name: "a last run that was stopped or ended without a result looks normal",
             entries: [entry("a", idle(last: Runner.interrupted)), entry("b", idle(last: .interrupted))], expected: .normal),
    LookCase(name: "a paused job whose last run failed looks normal",
             entries: [entry("a", enabled: false, .paused(last: lastRun(crashed)))], expected: .normal),
    LookCase(name: "a last run that failed before a pause and a resume looks normal",
             entries: [armedAfterItsLastRun(entry("a", idle(last: .timedOut)))], expected: .normal),
    LookCase(name: "automatic runs that are off need the person while a job is enabled",
             entries: [entry("a", idle())], scheduler: off, expected: .attention),
    LookCase(name: "automatic runs that are broken need the person while a job is enabled",
             entries: [entry("a", idle())], scheduler: broken, expected: .attention),
    LookCase(name: "a last check that ended on a full disk needs the person, as jugi scheduler status says not working",
             entries: [entry("a", idle())], scheduler: diskFull, expected: .attention),
    LookCase(name: "a launch file that macOS has not loaded needs the person",
             entries: [entry("a", idle())], scheduler: scheduler(.broken([.notLoaded]), .notLoaded), expected: .attention),
    LookCase(name: "broken automatic runs win over a running job", entries: [entry("a", running(since: now))], scheduler: broken, expected: .attention),
    LookCase(name: "off with only paused jobs looks normal", entries: [entry("a", enabled: false, .paused)], scheduler: off, expected: .normal),
    LookCase(name: "broken with only paused jobs looks normal", entries: [entry("a", enabled: false, .paused)], scheduler: broken, expected: .normal),
    LookCase(name: "off with no jobs looks normal", entries: [], scheduler: off, expected: .normal),
    LookCase(name: "before launchd answers, the scheduler does not change the look", entries: [entry("a", idle())], scheduler: nil, expected: .normal),
    LookCase(name: "a job that could not be read needs the person", entries: [entry("a", idle())], problems: ["unreadable"], expected: .attention),
    LookCase(name: "a job that could not be read wins over a running one",
             entries: [entry("a", running(since: now))], problems: ["unreadable"], expected: .attention),
]

@Test(arguments: lookCases)
func theIconLook(_ test: LookCase) {
    #expect(snapshot(test.entries, problems: test.problems, scheduler: test.scheduler).look == test.expected)
}

/// A job whose last run failed waits for its next run as any idle job does.
@Test func rowsGoAttentionThenRunningThenIdleByNextRunThenPausedAndTiesGoByNameThenID() {
    let tomorrow = local("2026-12-10 09:00")
    let entries = [
        entry("zeta", name: "Zeta", enabled: false, .paused),
        entry("beta", name: "beta", idle(next: tomorrow)),
        entry("gamma", name: "Gamma", idle(next: nil)),
        entry("delta", name: "Delta", idle(next: local("2026-12-09 12:00"), last: crashed)),
        entry("alpha", name: "Alpha", idle(next: local("2026-12-09 12:00"))),
        entry("build-b", name: "Build B", running(since: now)),
        entry("report", name: "Report", attention()),
        entry("alpha-10", name: "alpha 10", idle(next: tomorrow)),
        entry("same-b", name: "Same", idle(next: tomorrow)),
        entry("alpha-9", name: "Alpha 9", idle(next: tomorrow)),
        entry("same-a", name: "Same", idle(next: tomorrow)),
        entry("build-a", name: "Build A", running(since: now)),
        entry("pause-a", name: "Archive", enabled: false, .paused),
    ]
    #expect(snapshot(entries).rows.map(\.id.rawValue) == [
        "report", "build-a", "build-b", "alpha", "delta", "alpha-9", "alpha-10", "beta", "same-a", "same-b", "gamma", "pause-a", "zeta",
    ])
}

struct LineCase: CustomTestStringConvertible, Sendable {
    let status: JobStatus
    let expected: String
    var enabled = true

    var testDescription: String { expected }
}

private let lineCases: [LineCase] = [
    LineCase(status: idle(), expected: "Next run today 11:00 · Not run yet"),
    LineCase(status: idle(last: .succeeded(summary: "Posted.")), expected: "Next run today 11:00 · Last run succeeded"),
    LineCase(status: idle(last: .failed(exitCode: 1, message: "crashed")), expected: "Next run today 11:00 · Last run failed (exit code 1)"),
    LineCase(status: idle(last: .failed(exitCode: nil, message: "interrupted")), expected: "Next run today 11:00 · Last run was stopped"),
    LineCase(status: idle(last: .failed(exitCode: nil, message: "the run stopped without recording an outcome")),
             expected: "Next run today 11:00 · Last run ended without a result"),
    LineCase(status: idle(last: .failed(exitCode: nil, message: "claude is not on the PATH of your login shell.")),
             expected: "Next run today 11:00 · Last run failed"),
    LineCase(status: idle(last: .timedOut), expected: "Next run today 11:00 · Last run timed out"),
    LineCase(status: idle(last: .blocked(gitHubLogin)), expected: "Next run today 11:00 · Last run was blocked"),
    LineCase(status: idle(last: .skipped(.overlap)), expected: "Next run today 11:00 · Last run was skipped"),
    LineCase(status: idle(next: nil), expected: "No next run · Not run yet"),
    LineCase(status: idle(next: nil, last: .succeeded(summary: "Posted.")), expected: "No next run · Last run succeeded"),
    LineCase(status: running(since: now), expected: "Running for less than a minute"),
    LineCase(status: running(since: now.addingTimeInterval(-59)), expected: "Running for less than a minute"),
    LineCase(status: running(since: now.addingTimeInterval(-60)), expected: "Running for 1 min"),
    LineCase(status: running(since: now.addingTimeInterval(-3599)), expected: "Running for 59 min"),
    LineCase(status: running(since: now.addingTimeInterval(-3600)), expected: "Running for 1 h 0 min"),
    LineCase(status: running(since: now.addingTimeInterval(-7500)), expected: "Running for 2 h 5 min"),
    LineCase(status: .paused, expected: "Paused", enabled: false),
    LineCase(status: .paused(last: lastRun(.succeeded(summary: "Posted."))), expected: "Paused · Last run succeeded", enabled: false),
    LineCase(status: .paused(last: lastRun(.blocked(gitHubLogin))), expected: "Paused · Last run was blocked", enabled: false),
    LineCase(status: attention(), expected: "Blocked today 09:41 · Runs are on hold"),
    LineCase(status: attention(), expected: "Blocked today 09:41 · Paused", enabled: false),
]

@Test(arguments: lineCases)
func theRowLine(_ test: LineCase) throws {
    let row = try #require(snapshot([entry("job", enabled: test.enabled, test.status)]).rows.first)
    #expect(row.line == test.expected)
}

/// A paused job whose run ended blocked after the pause needs attention as an enabled job does: the icon, the first
/// row, and the block. It stays paused, so its menu offers Resume in place of Pause.
@Test func aPausedJobThatNeedsAttentionComesFirstWithItsBlockAndOffersResume() throws {
    let shown = snapshot([entry("a", name: "Alpha", idle()), entry("b", name: "Beta", enabled: false, attention(), notSkipped: runID)])
    #expect(shown.look == .attention)
    let row = try #require(shown.rows.first)
    #expect(row.id.rawValue == "b")
    #expect(row.mark == .attention)
    #expect(row.block?.headline == "GitHub CLI: login needed")
    #expect(row.block?.explanation == "gh asked for gh auth login.")
    #expect(row.actions == [.runNow, .resume, .edit, .showRunFolder, .delete])
}

struct TimeCase: CustomTestStringConvertible, Sendable {
    let time: Date
    let words: String

    var testDescription: String { words }
}

private let timeCases: [TimeCase] = [
    TimeCase(time: local("2026-12-09 14:30"), words: "today 14:30"),
    TimeCase(time: utc("2026-12-10T02:00:00Z"), words: "today 21:00"),
    TimeCase(time: local("2026-12-10 00:00"), words: "tomorrow 00:00"),
    TimeCase(time: local("2026-12-10 09:00"), words: "tomorrow 09:00"),
    TimeCase(time: local("2026-12-11 10:00"), words: "Fri 10:00"),
    TimeCase(time: local("2026-12-15 08:00"), words: "Tue 08:00"),
    TimeCase(time: local("2026-12-16 08:00"), words: "Dec 16 08:00"),
    TimeCase(time: local("2026-12-31 23:59"), words: "Dec 31 23:59"),
    TimeCase(time: local("2027-01-05 10:00"), words: "Jan 5, 2027 10:00"),
    TimeCase(time: local("2026-12-09 09:41"), words: "today 09:41"),
    TimeCase(time: local("2026-12-08 23:15"), words: "yesterday 23:15"),
    TimeCase(time: local("2026-12-07 08:00"), words: "Mon 08:00"),
    TimeCase(time: local("2026-12-03 08:00"), words: "Thu 08:00"),
    TimeCase(time: local("2026-12-02 08:00"), words: "Dec 2 08:00"),
    TimeCase(time: local("2025-12-24 10:00"), words: "Dec 24, 2025 10:00"),
]

@Test(arguments: timeCases)
func timesAreWordsRelativeToTodayInTheCalendarsTimeZone(_ test: TimeCase) throws {
    let future = test.time > now
    let row = try #require(snapshot([entry("job", future ? idle(next: test.time) : attention(endedAt: test.time))]).rows.first)
    #expect(row.line == (future ? "Next run \(test.words) · Not run yet" : "Blocked \(test.words) · Runs are on hold"))
}

struct BlockCase: CustomTestStringConvertible, Sendable {
    let reason: BlockReason
    let on: String
    let headline: String

    var testDescription: String { headline }
}

private let blockCases: [BlockCase] = [
    BlockCase(reason: .authentication, on: "GitHub CLI", headline: "GitHub CLI: login needed"),
    BlockCase(reason: .permission, on: "Linear MCP", headline: "Linear MCP: permission needed"),
    BlockCase(reason: .precheck, on: "gh auth status --hostname github.com", headline: "Precheck failed"),
    BlockCase(reason: .other, on: "Slack", headline: "Blocked by Slack"),
    BlockCase(reason: .authentication, on: Block.unknownPlatform, headline: "Login needed"),
    BlockCase(reason: .permission, on: Block.unknownPlatform, headline: "Permission needed"),
    BlockCase(reason: .precheck, on: Block.unknownPlatform, headline: "Precheck failed"),
    BlockCase(reason: .other, on: Block.unknownPlatform, headline: "Blocked"),
]

@Test(arguments: blockCases)
func aBlockedRowSaysWhatBlockedItAndKeepsTheAgentsExplanation(_ test: BlockCase) throws {
    let detail = String(repeating: "The agent ran gh api user, and gh asked for gh auth login.\n", count: 10)
    let block = try #require(snapshot([entry("job", attention(Block(reason: test.reason, on: test.on, detail: detail)))]).rows.first?.block)
    #expect([block.headline, block.explanation, block.run.rawValue] == [test.headline, detail, runID.rawValue])
    #expect(block.fix == nil)
}

/// jugi show prints the fix after the detail, so the row keeps it apart from the explanation, which it cuts to three lines.
@Test func aBlockedRowHasTheFixThatJugiWroteApartFromTheExplanation() throws {
    let detail = String(repeating: "The Linear MCP server asked for a login before it would list the issues.\n", count: 10)
    let fix = "Log in with claude mcp login linear."
    let blocked = attention(Block(reason: .authentication, on: "Linear MCP", detail: detail, fix: fix))
    let block = try #require(snapshot([entry("job", blocked)]).rows.first?.block)
    #expect(block.explanation == detail)
    #expect(block.fix == fix)
}

struct PrecheckCase: CustomTestStringConvertible, Sendable {
    let name: String
    let detail: String
    let printed: String?
    let explanation: String

    var testDescription: String { name }
}

private let gitHubStatus = "github.com\n  X Failed to log in to github.com account octo (default)\n  - To log in again, run: gh auth login -h github.com"

private let precheckCases: [PrecheckCase] = [
    PrecheckCase(name: "lines it printed", detail: "- To log in again, run: gh auth login -h github.com", printed: gitHubStatus, explanation: gitHubStatus),
    PrecheckCase(
        name: "nothing printed", detail: "The precheck exited with code 1 and printed nothing.", printed: nil,
        explanation: "The precheck exited with code 1 and printed nothing."
    ),
    PrecheckCase(
        name: "out of time after printing", detail: "The precheck did not finish within 1 minute.", printed: "Waiting for github.com…",
        explanation: "The precheck did not finish within 1 minute.\nWaiting for github.com…"
    ),
]

@Test(arguments: precheckCases)
func aPrecheckBlockSaysWhatThePrecheckPrintedAndTheOpenRowHasTheWholeCommand(_ test: PrecheckCase) throws {
    let command = "gh auth status --hostname github.com || { echo 'Log in with gh auth login, then run the job again.'; exit 1; }"
    var blocked = entry("job", attention(Block(reason: .precheck, on: String(command.prefix(80)), detail: test.detail)))
    blocked.job.settings.precheck = command
    blocked.precheckOutput = test.printed
    let row = try #require(snapshot([blocked]).rows.first)
    #expect(row.block == BlockText(headline: "Precheck failed", explanation: test.explanation, command: command, commandIsCurrent: true, run: runID))
}

struct PrecheckCommandCase: CustomTestStringConvertible, Sendable {
    let name: String
    let ran: String
    let now: String?
    let shown: String?
    let isCurrent: Bool

    var testDescription: String { name }
}

private let shortCheck = "gh auth status"
private let longCheck = "gh auth status --hostname github.com || { echo 'Log in with gh auth login, then run the job again.'; exit 1; }"
private let longCheckEdited = longCheck.replacingOccurrences(of: "exit 1", with: "exit 2")

private let precheckCommandCases: [PrecheckCommandCase] = [
    PrecheckCommandCase(name: "short, unchanged", ran: shortCheck, now: "gh  auth\tstatus", shown: "gh  auth\tstatus", isCurrent: false),
    PrecheckCommandCase(name: "short, edited since", ran: shortCheck, now: "gh auth status --active", shown: shortCheck, isCurrent: false),
    PrecheckCommandCase(name: "short, removed since", ran: shortCheck, now: nil, shown: shortCheck, isCurrent: false),
    PrecheckCommandCase(name: "long, unchanged", ran: String(longCheck.prefix(80)), now: longCheck, shown: longCheck, isCurrent: true),
    PrecheckCommandCase(name: "long, edited after 80 characters", ran: String(longCheck.prefix(80)), now: longCheckEdited, shown: longCheckEdited, isCurrent: true),
    PrecheckCommandCase(name: "long, removed since", ran: String(longCheck.prefix(80)), now: nil, shown: nil, isCurrent: false),
    PrecheckCommandCase(name: "without words", ran: "unknown", now: shortCheck, shown: shortCheck, isCurrent: true),
]

@Test(arguments: precheckCommandCases)
func theOpenRowShowsThePrecheckCommandThatRanOrSaysItIsTheCurrentOne(_ test: PrecheckCommandCase) throws {
    var blocked = entry("job", attention(Block(reason: .precheck, on: test.ran, detail: "- Run gh auth login")))
    blocked.job.settings.precheck = test.now
    let block = try #require(snapshot([blocked]).rows.first?.block)
    #expect(block.command == test.shown)
    #expect(block.commandIsCurrent == test.isCurrent)
}

@Test func onlyARowThatNeedsAttentionHasABlock() {
    let rows = snapshot([entry("a", idle()), entry("b", running(since: now)), entry("c", enabled: false, .paused), entry("d", idle(last: crashed))]).rows
    #expect(rows.allSatisfy { $0.block == nil })
}

struct NoticeCase: CustomTestStringConvertible, Sendable {
    let name: String
    let scheduler: SchedulerReport
    let expected: Notice?

    var testDescription: String { name }
}

private func notWorking(_ lines: String..., fix: String? = nil, repair: Bool = false) -> Notice {
    Notice(kind: .broken, title: "Automatic runs are not working", lines: lines, fix: fix, actionTitle: repair ? "Repair" : nil)
}

/// The fix that `jugi scheduler status` gives for the one problem it finds, which the notice shows as status words it.
private func statusFix(_ scheduler: SchedulerReport) -> String {
    precondition(scheduler.findings.count == 1)
    return scheduler.findings[0].fix
}

private let unwritable = SchedulerFault.heartbeatUnwritable(folder: "/Users/someone/.jugi/scheduler", problem: "Permission denied")
private let unreadableJobs = SchedulerFault.jobsUnreadable(folder: "/Users/someone/.jugi/jobs", problem: "Permission denied")

private let noticeCases: [NoticeCase] = [
    NoticeCase(name: "on", scheduler: working, expected: nil),
    NoticeCase(name: "on, before a check has ended", scheduler: scheduler(.ok, .loaded(lastEnd: nil)), expected: nil),
    NoticeCase(name: "off", scheduler: off, expected: Notice(
        kind: .off, title: "Automatic runs are off", lines: ["Jobs run only when you start them."], actionTitle: "Turn on"
    )),
    NoticeCase(name: "loaded with no launch file", scheduler: scheduler(.off, .loaded(lastEnd: .exited(0))),
               expected: notWorking("macOS has automatic runs loaded, but their launch file is gone.", repair: true)),
    NoticeCase(name: "off, when launchd does not answer", scheduler: scheduler(.off, .unknown("launchctl did not answer.")),
               expected: notWorking(
                   "There is no launch file that starts automatic runs.", "jugi cannot ask macOS about automatic runs: launchctl did not answer.",
                   fix: noAnswerFix("scheduler status"), repair: true
               )),
    NoticeCase(name: "an unreadable launch file, without the words of the file's format",
               scheduler: scheduler(.broken([.entryUnreadable(path: "/x/a.plist", problem: "ProgramArguments is not a program followed by tick.")])),
               expected: notWorking("The launch file that starts automatic runs cannot be read.", repair: true)),
    NoticeCase(name: "a missing program that launchd could not start",
               scheduler: scheduler(.broken([.programMissing(path: "/opt/jugi/bin/jugi")]), .loaded(lastEnd: .exited(EX_CONFIG))),
               expected: notWorking(
                   "The jugi program that automatic runs start is missing: /opt/jugi/bin/jugi",
                   "macOS could not start the last check that starts jobs on time.", repair: true
               )),
    NoticeCase(name: "no heartbeat", scheduler: broken,
               expected: notWorking("The check that starts jobs on time has not run yet.", fix: "Read \(tickLog).")),
    NoticeCase(name: "an old heartbeat", scheduler: scheduler(.broken([.heartbeatStale(last: local("2026-12-08 23:59"))])),
               expected: notWorking("The check that starts jobs on time last ran yesterday 23:59.", fix: "Read \(tickLog).")),
    NoticeCase(name: "a heartbeat ahead of the clock", scheduler: scheduler(.broken([.heartbeatStale(last: local("2026-12-09 10:10"))])),
               expected: notWorking(
                   "The last check that starts jobs on time is dated today 10:10, which is after now.", fix: "Wait a minute for the next tick."
               )),
    NoticeCase(name: "an unwritable scheduler folder", scheduler: scheduler(.broken([unwritable])),
               expected: notWorking(
                   "The check that starts jobs on time cannot write to /Users/someone/.jugi/scheduler: Permission denied.",
                   fix: statusFix(scheduler(.broken([unwritable])))
               )),
    NoticeCase(name: "an unreadable jobs folder", scheduler: scheduler(.broken([unreadableJobs])),
               expected: notWorking(
                   "The check that starts jobs on time cannot read the jobs in /Users/someone/.jugi/jobs: Permission denied.",
                   fix: statusFix(scheduler(.broken([unreadableJobs])))
               )),
    NoticeCase(name: "not loaded", scheduler: scheduler(.broken([.notLoaded]), .notLoaded),
               expected: notWorking("macOS has not loaded the launch file that starts automatic runs.", repair: true)),
    NoticeCase(name: "a last check that ended on a full disk", scheduler: diskFull,
               expected: notWorking("The last check that starts jobs on time stopped because the disk is full.", fix: statusFix(diskFull))),
    NoticeCase(name: "a last check that failed", scheduler: scheduler(.ok, .loaded(lastEnd: .exited(1))),
               expected: notWorking("The last check that starts jobs on time ended with exit code 1.", fix: "Read \(tickLog).")),
    NoticeCase(name: "a last check that crashed", scheduler: scheduler(.ok, .loaded(lastEnd: .signal(SIGABRT, name: "Abort trap"))),
               expected: notWorking(
                   "Signal 6 (Abort trap) ended the last check that starts jobs on time.",
                   fix: "Read the newest jugi report in /Users/someone/Library/Logs/DiagnosticReports."
               )),
    NoticeCase(name: "launchd does not answer", scheduler: scheduler(.ok, .unknown("launchctl did not answer.")),
               expected: notWorking("jugi cannot ask macOS about automatic runs: launchctl did not answer.", fix: noAnswerFix("scheduler status"))),
    NoticeCase(name: "every problem, one line each in order, and each fix once",
               scheduler: scheduler(
                   .broken([.programMissing(path: "/opt/jugi/bin/jugi"), .heartbeatStale(last: local("2026-12-09 09:55")), unwritable]),
                   .loaded(lastEnd: .exited(1))
               ),
               expected: notWorking(
                   "The jugi program that automatic runs start is missing: /opt/jugi/bin/jugi",
                   "The check that starts jobs on time last ran today 09:55.",
                   "The check that starts jobs on time cannot write to /Users/someone/.jugi/scheduler: Permission denied.",
                   "The last check that starts jobs on time ended with exit code 1.",
                   fix: "Read \(tickLog). " + statusFix(scheduler(.broken([unwritable]))), repair: true
               )),
]

@Test(arguments: noticeCases)
func theNoticeSaysWhatJugiSchedulerStatusSays(_ test: NoticeCase) {
    #expect(snapshot([entry("a", idle())], scheduler: test.scheduler).notice == test.expected)
}

@Test func beforeLaunchdAnswersThereIsNoNotice() {
    #expect(snapshot([entry("a", idle())], scheduler: nil).notice == nil)
}

struct ActionCase: CustomTestStringConvertible, Sendable {
    let name: String
    let entry: JobEntry
    let expected: [RowAction]

    var testDescription: String { name }
}

private let actionCases: [ActionCase] = [
    ActionCase(name: "idle without runs", entry: entry("a", idle()), expected: [.runNow, .pause, .edit, .delete]),
    ActionCase(name: "idle with a run and a conversation", entry: entry("a", idle(), notSkipped: runID, withSession: olderRunID),
               expected: [.runNow, .pause, .edit, .openConversation, .copyCommand, .showRunFolder, .delete]),
    ActionCase(name: "needs attention with a run and no conversation", entry: entry("a", attention(), notSkipped: runID),
               expected: [.runNow, .pause, .edit, .showRunFolder, .delete]),
    ActionCase(name: "running", entry: entry("a", running(since: now), notSkipped: runID, withSession: olderRunID),
               expected: [.stopRun, .pause, .edit, .openConversation, .copyCommand, .showRunFolder]),
    ActionCase(name: "running a paused job", entry: entry("a", enabled: false, running(since: now), notSkipped: runID),
               expected: [.stopRun, .resume, .edit, .showRunFolder]),
    ActionCase(name: "paused without runs", entry: entry("a", enabled: false, .paused), expected: [.runNow, .resume, .edit, .delete]),
    ActionCase(name: "paused with a run and a conversation", entry: entry("a", enabled: false, .paused, notSkipped: runID, withSession: runID),
               expected: [.runNow, .resume, .edit, .openConversation, .copyCommand, .showRunFolder, .delete]),
]

@Test(arguments: actionCases)
func theActionsOfARow(_ test: ActionCase) throws {
    let row = try #require(snapshot([test.entry]).rows.first)
    #expect(row.actions == test.expected)
    #expect(row.newestRunNotSkipped == test.entry.newestRunNotSkipped)
    #expect(row.newestRunWithSession == test.entry.newestRunWithSession)
}

/// While the person's stop of a run waits for the run to end, the row reads Stopping… and offers no second Stop run.
/// A job that is not running reads as usual even when it is still among the jobs being stopped.
@Test func aRunningRowWhoseRunIsBeingStoppedReadsStopping() throws {
    let id = try JobID("a")
    let stopping = try #require(snapshot([entry("a", running(since: now), notSkipped: runID)], stopping: [id]).rows.first)
    #expect(stopping.line == "Stopping…")
    #expect(stopping.mark == .running)
    #expect(stopping.actions == [.pause, .edit, .showRunFolder])
    let running = try #require(snapshot([entry("a", running(since: now), notSkipped: runID)], stopping: [try JobID("b")]).rows.first)
    #expect(running.line == "Running for less than a minute")
    for status in [idle(last: Runner.interrupted), .paused(last: lastRun(Runner.interrupted)), attention()] {
        let other = try #require(snapshot([entry("a", status)], stopping: [id]).rows.first)
        #expect(other == snapshot([entry("a", status)]).rows.first)
        #expect(!other.actions.contains(.stopRun))
    }
}

@Test func aRowShowsTheJobsNameAndMark() {
    let rows = snapshot([
        entry("a", name: "Attention", attention()), entry("b", name: "Running", running(since: now)),
        entry("c", name: "Idle", idle()), entry("d", name: "Paused", enabled: false, .paused), entry("e", name: "Failed", idle(last: .timedOut)),
    ]).rows
    #expect(rows.map(\.name) == ["Attention", "Running", "Failed", "Idle", "Paused"])
    #expect(rows.map(\.mark) == [.attention, .running, .failed, .idle, .paused])
}

@Test func withNoJobsAndNoProblemsTheSnapshotSaysHowToStart() {
    let empty = snapshot([])
    #expect(empty.emptyMessage == "No jobs yet. Add a job to run an agent or a shell command on a schedule.")
    #expect(empty.rows.isEmpty)

    let unreadable = snapshot([], problems: ["jobs/a/job.json: It is not valid JSON."])
    #expect(unreadable.emptyMessage == nil)
    #expect(unreadable.problems == ["jobs/a/job.json: It is not valid JSON."])

    #expect(snapshot([entry("a", idle())]).emptyMessage == nil)
}

struct LastRunCase: CustomTestStringConvertible, Sendable {
    let name: String
    let outcome: Outcome
    let headline: String
    let explanation: String
    var fix: String?
    var time = "Ended yesterday 09:30"
    /// The run failed or timed out by itself.
    var failure = false

    var testDescription: String { name }
}

private let stopped = """
    Something stopped the run before it finished, such as Stop run, jugi stop, the Mac shutting down or restarting, or \
    Control-C in the terminal that started it.
    """
private let noResult = """
    The run stopped without recording how it ended, so jugi does not know what happened. Runs end this way when the Mac loses \
    power, when the disk is full, or when jugi is forced to quit during the run.
    """
private let moreTime = "To give runs more time, choose Edit… and raise Time limit (minutes) under Advanced."

private let lastRunCases: [LastRunCase] = [
    LastRunCase(
        name: "blocked", outcome: .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login.", fix: "Log in with gh auth login.")),
        headline: "GitHub CLI: login needed", explanation: "gh asked for gh auth login.", fix: "Log in with gh auth login."
    ),
    LastRunCase(
        name: "failed with an exit code", outcome: .failed(exitCode: 1, message: "claude exited with code 1 without a result."),
        headline: "Failed with exit code 1", explanation: "claude exited with code 1 without a result.", failure: true
    ),
    LastRunCase(
        name: "failed before the agent started", outcome: .failed(exitCode: nil, message: "claude is not on the PATH of your login shell."),
        headline: "Failed", explanation: "claude is not on the PATH of your login shell.", failure: true
    ),
    LastRunCase(name: "stopped", outcome: Runner.interrupted, headline: "Stopped", explanation: stopped),
    LastRunCase(
        name: "timed out", outcome: .timedOut, headline: "Timed out",
        explanation: "The run went past the job's time limit, so jugi stopped it. The time limit is 60 minutes.", fix: moreTime, failure: true
    ),
    LastRunCase(name: "ended without a result", outcome: .interrupted, headline: "Ended without a result", explanation: noResult, time: "Started yesterday 09:30"),
]

/// A run that failed or timed out gives the row of a job that is not paused a red mark and shows its box by itself. The
/// box has no Run again, because the job's runs are not on hold. Any other box is closed until the person opens it, as
/// after a pause or a resume clears a block, and the line then names the last run only by its outcome.
@Test(arguments: lastRunCases, [true, false])
func aRowWhoseLastRunWentWrongHasTheBoxThatSaysWhatWentWrong(_ test: LastRunCase, enabled: Bool) throws {
    let status = enabled ? idle(last: test.outcome) : .paused(last: lastRun(test.outcome))
    let row = try #require(snapshot([entry("job", enabled: enabled, status)]).rows.first)
    let failed = enabled && test.failure
    #expect(row.lastRun == LastRunText(
        text: BlockText(headline: test.headline, explanation: test.explanation, fix: test.fix, run: olderRunID), time: test.time, isOpen: failed
    ))
    #expect(row.mark == (failed ? .failed : enabled ? .idle : .paused))
    #expect(row.actions == [.runNow, enabled ? .pause : .resume, .edit, failed ? .hideWhatWentWrong : .showWhatWentWrong, .delete])
    #expect(row.block == nil)
}

/// Status counts only a run that ended after the job was last armed, as when a pause or a resume came after the failure.
@Test(arguments: [crashed, .timedOut])
func aFailureFromBeforeAPauseOrAResumeGetsNoRedMarkAndNoBoxByItself(_ outcome: Outcome) throws {
    let shown = snapshot([armedAfterItsLastRun(entry("job", idle(last: outcome)))])
    let row = try #require(shown.rows.first)
    #expect(row.mark == .idle)
    #expect(row.lastRun?.isOpen == false)
    #expect(row.actions.contains(.showWhatWentWrong))
    #expect(shown.look == .normal)
}

/// The red mark stays, and the box shows by itself again for the next run that fails or times out.
@Test func aBoxThatThePersonHidStaysHiddenForItsRunOnly() throws {
    let id = try JobID("job")
    let hidden: [JobID: BoxChoice] = [id: .hidden(olderRunID)]
    let failed = snapshot([entry("job", idle(last: crashed))], boxes: hidden)
    let row = try #require(failed.rows.first)
    #expect(row.mark == .failed)
    #expect(row.lastRun?.isOpen == false)
    #expect(row.actions == [.runNow, .pause, .edit, .showWhatWentWrong, .delete])
    #expect(failed.look == .attention)
    #expect(failed.keeping(hidden) == hidden)
    #expect(snapshot([entry("job", idle(last: crashed))], boxes: [id: .shown]).rows.first?.lastRun?.isOpen == true)

    let newer = LastRun(runID: runID, outcome: .timedOut, endedAt: local("2026-12-09 09:50"))
    let next = snapshot([entry("job", .idle(last: newer, nextFire: local("2026-12-09 11:00")))], boxes: hidden)
    #expect(next.rows.first?.lastRun?.isOpen == true)
    #expect(next.keeping(hidden).isEmpty)
    #expect(snapshot([entry("job", running(since: now))], boxes: hidden).keeping(hidden).isEmpty)
}

@Test(arguments: [1, 90])
func aTimeOutSaysTheTimeLimitInTheJobsSettings(_ minutes: Int) throws {
    var timedOut = entry("job", idle(last: .timedOut))
    timedOut.job.settings.timeoutMinutes = minutes
    let text = try #require(snapshot([timedOut]).rows.first?.lastRun?.text)
    #expect(text.explanation == "The run went past the job's time limit, so jugi stopped it. The time limit is \(minutes == 1 ? "1 minute" : "90 minutes").")
}

@Test func aLastRunThatAPrecheckBlockedSaysWhatThePrecheckPrintedAndHasTheCommand() throws {
    let command = "gh auth status --hostname github.com || { echo 'Log in with gh auth login, then run the job again.'; exit 1; }"
    let block = Block(reason: .precheck, on: String(command.prefix(80)), detail: "- To log in again, run: gh auth login -h github.com")
    var paused = entry("job", enabled: false, .paused(last: lastRun(.blocked(block))))
    paused.job.settings.precheck = command
    paused.precheckOutput = gitHubStatus
    let text = try #require(snapshot([paused]).rows.first?.lastRun?.text)
    #expect(text == BlockText(headline: "Precheck failed", explanation: gitHubStatus, command: command, commandIsCurrent: true, run: olderRunID))
}

struct NoBoxCase: CustomTestStringConvertible, Sendable {
    let name: String
    let entry: JobEntry

    var testDescription: String { name }
}

private let noBoxCases: [NoBoxCase] = [
    NoBoxCase(name: "idle, the last run succeeded", entry: entry("job", idle(last: .succeeded(summary: "Posted.")))),
    NoBoxCase(name: "idle, the last run was skipped", entry: entry("job", idle(last: .skipped(.overlap)))),
    NoBoxCase(name: "idle, not run yet", entry: entry("job", idle())),
    NoBoxCase(name: "paused, the last run succeeded", entry: entry("job", enabled: false, .paused(last: lastRun(.succeeded(summary: "Posted."))))),
    NoBoxCase(name: "paused, not run yet", entry: entry("job", enabled: false, .paused)),
    NoBoxCase(name: "running", entry: entry("job", running(since: now))),
    NoBoxCase(name: "needs attention", entry: entry("job", attention())),
    NoBoxCase(name: "needs attention, paused", entry: entry("job", enabled: false, attention())),
]

/// A job that needs attention already shows its block, and a running row's line names no last run.
@Test(arguments: noBoxCases)
func aRowOffersNoBoxWhenItsLastRunSucceededOrWasSkippedOrTheJobIsRunningOrNeedsAttention(_ test: NoBoxCase) throws {
    for boxes in [[:], [test.entry.job.id: .shown]] as [[JobID: BoxChoice]] {
        let row = try #require(snapshot([test.entry], boxes: boxes).rows.first)
        #expect(row.lastRun == nil)
        #expect(!row.actions.contains(.showWhatWentWrong) && !row.actions.contains(.hideWhatWentWrong))
    }
}

@Test func anOpenBoxIsOpenAndItsItemHidesIt() throws {
    let interrupted = entry("job", idle(last: Runner.interrupted), notSkipped: olderRunID)
    let other = entry("other", idle(last: Runner.interrupted))
    let closed = snapshot([interrupted, other])
    let open = snapshot([interrupted, other], boxes: [interrupted.job.id: .shown])
    #expect(closed.rows.map { $0.lastRun?.isOpen } == [false, false])
    #expect(open.rows.map { $0.lastRun?.isOpen } == [true, false])
    #expect(closed.rows.first?.actions == [.runNow, .pause, .edit, .showRunFolder, .showWhatWentWrong, .delete])
    #expect(open.rows.first?.actions == [.runNow, .pause, .edit, .showRunFolder, .hideWhatWentWrong, .delete])
    #expect(open.rows.first?.lastRun?.text == closed.rows.first?.lastRun?.text)
}

struct OfferCase: CustomTestStringConvertible, Sendable {
    let name: String
    let notSkipped: RunID?
    let withSession: RunID?
    let conversation: Bool
    let folder: Bool

    var testDescription: String { name }
}

private let earlierRunID = RunID("20261207T143000Z-s")!

private let offerCases: [OfferCase] = [
    OfferCase(name: "the run has a conversation", notSkipped: olderRunID, withSession: olderRunID, conversation: true, folder: true),
    OfferCase(name: "only an earlier run has a conversation", notSkipped: olderRunID, withSession: earlierRunID, conversation: false, folder: true),
    OfferCase(name: "the run is not among the newest runs read", notSkipped: nil, withSession: nil, conversation: false, folder: false),
    OfferCase(name: "the newest run that was not skipped is another", notSkipped: runID, withSession: runID, conversation: false, folder: false),
]

/// The box offers the row's Open last conversation and Show last run in Finder only when they act on the run it describes.
@Test(arguments: offerCases)
func theBoxOffersTheConversationAndTheFolderOfItsOwnRun(_ test: OfferCase) throws {
    let failed = entry("job", idle(last: .timedOut), notSkipped: test.notSkipped, withSession: test.withSession)
    let box = try #require(snapshot([failed]).rows.first?.lastRun)
    #expect(box.offersConversation == test.conversation)
    #expect(box.offersFolder == test.folder)
}

/// The run that is going has no box, but its row keeps the box open, so that the box describes that run when it ends.
@Test func anOpenBoxStaysOpenWhileTheJobRunsAndThenDescribesTheNewerRun() throws {
    let id = try JobID("job")
    let shown: [JobID: BoxChoice] = [id: .shown]
    let interrupted = snapshot([entry("job", idle(last: Runner.interrupted))], boxes: shown)
    #expect(interrupted.keeping(shown) == shown)
    let going = snapshot([entry("job", running(since: now))], boxes: interrupted.keeping(shown))
    #expect(going.rows.first?.lastRun == nil)
    #expect(going.keeping(interrupted.keeping(shown)) == shown)
    let newer = LastRun(runID: runID, outcome: .interrupted, endedAt: local("2026-12-09 09:50"))
    let ended = try #require(snapshot([entry("job", .idle(last: newer, nextFire: local("2026-12-09 11:00")))], boxes: going.keeping(shown)).rows.first)
    #expect(ended.lastRun?.isOpen == true)
    #expect(ended.lastRun?.text.run == runID)
    #expect(ended.lastRun?.text.headline == "Ended without a result")
    #expect(ended.lastRun?.time == "Started today 09:50")
}

struct ClosingCase: CustomTestStringConvertible, Sendable {
    let name: String
    let entries: [JobEntry]

    var testDescription: String { name }
}

private let closingCases: [ClosingCase] = [
    ClosingCase(name: "a newer run succeeded", entries: [entry("job", idle(last: .succeeded(summary: "Posted.")))]),
    ClosingCase(name: "a newer run was blocked, and the job needs attention", entries: [entry("job", attention())]),
    ClosingCase(name: "the job has no run left", entries: [entry("job", idle())]),
    ClosingCase(name: "the job was deleted", entries: [entry("other", idle(last: .timedOut))]),
]

/// Otherwise the box would open by itself at the next run that goes wrong, which the person did not ask to see.
@Test(arguments: closingCases)
func theBoxClosesWhenTheRowNoLongerHasOne(_ test: ClosingCase) throws {
    let id = try JobID("job")
    #expect(snapshot(test.entries, boxes: [id: .shown]).keeping([id: .shown]).isEmpty)
}

@Test func aBoxThatThePersonDidNotOpenStaysClosed() {
    let shown = snapshot([entry("job", idle(last: Runner.interrupted)), entry("b", running(since: now))])
    #expect(shown.rows.first { $0.id.rawValue == "job" }?.lastRun?.isOpen == false)
    #expect(shown.keeping([:]).isEmpty)
}

/// What --dump-state prints for a row's mark and box, with the keys in a fixed order.
@Test func theJSONOfARowHasItsBoxOfWhatWentWrong() throws {
    let failed = entry("job", idle(last: crashed), notSkipped: olderRunID)
    guard case .object(let shown) = snapshot([failed]).json, case .array(let rows)? = shown.first(where: { $0.key == "rows" })?.value,
          case .object(let row)? = rows.first, let box = row.first(where: { $0.key == "lastRun" })?.value
    else { throw Failure("the snapshot JSON has no rows.0.lastRun") }
    #expect(row.first { $0.key == "mark" }?.value.serialized(expandedLevels: 0) == #""failed""#)
    #expect(box.serialized(expandedLevels: 0) == """
        {"text": {"headline": "Failed with exit code 1", "explanation": "crashed", "fix": null, "command": null, \
        "commandIsCurrent": false, "run": "20261208T143000Z-s"}, "time": "Ended yesterday 09:30", \
        "offersConversation": false, "offersFolder": true, "open": true}
        """)
    #expect(row.map(\.key) == ["id", "name", "mark", "line", "lastRun", "block", "newestRunNotSkipped", "newestRunWithSession", "actions"])
}
