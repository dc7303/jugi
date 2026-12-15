import Foundation
import JugiCore

/// `boxes` holds what the person chose for the boxes of what went wrong, `stopping` the jobs whose run the person asked
/// to stop, and `kept` what `arrangement.json` gave. The rows follow the person's arrangement, except that a job that
/// needs attention shows at the top while it does.
public func makeSnapshot(
    _ state: MenuState, now: Date, calendar: Calendar, boxes: [JobID: BoxChoice] = [:], stopping: Set<JobID> = [],
    kept: Arrangement.Kept = Arrangement.Kept()
) -> Snapshot {
    let words = TimeWords(now: now, calendar: calendar)
    let arrangement = kept.arrangement.holding(state.entries)
    let rows = Dictionary(
        state.entries.map { entry in
            (entry.job.id, row(entry, now: now, words: words, box: boxes[entry.job.id], stopping: stopping.contains(entry.job.id)))
        },
        uniquingKeysWith: { first, _ in first }
    )
    func shown(_ jobs: [JobID], pinned: Bool) -> [Row] {
        jobs.compactMap { rows[$0] }.filter { ($0.mark == .attention) == pinned }
    }
    let schedulerNeedsPerson = state.scheduler.map { !$0.check.passed } == true && state.entries.contains { $0.job.enabled }
    let look: IconLook =
        if rows.values.contains(where: { [.attention, .failed].contains($0.mark) }) || schedulerNeedsPerson || !state.problems.isEmpty { .attention }
        else if rows.values.contains(where: { $0.mark == .running }) { .running }
        else { .normal }
    return Snapshot(
        look: look,
        notice: state.scheduler.flatMap { notice($0, now: now, words: words) },
        pinned: shown(arrangement.jobs, pinned: true),
        loose: shown(arrangement.loose, pinned: false),
        groups: arrangement.headings.map { RowGroup(id: $0.id, name: $0.name, rows: shown($0.jobs, pinned: false)) },
        arrangement: arrangement,
        problems: state.problems + [kept.problem.map { "\($0) The panel shows the automatic order until you arrange it again." }].compactMap { $0 },
        emptyMessage: rows.isEmpty && state.problems.isEmpty ? "No jobs yet. Add a job to run an agent or a shell command on a schedule." : nil,
        terminals: state.terminals
    )
}

/// Says what `jugi scheduler status` says: nothing when the scheduler is on, and otherwise a line for each problem in
/// the app's words. The action runs `jugi scheduler on`, so the notice offers it only when that is a fix, and shows the
/// other fixes in the words of `status`.
private func notice(_ scheduler: SchedulerReport, now: Date, words: TimeWords) -> Notice? {
    let check = scheduler.check
    guard !check.passed else { return nil }
    var fixes: [String] = []
    for finding in scheduler.findings where !finding.fixIsTurningOn && !fixes.contains(finding.fix) { fixes.append(finding.fix) }
    let fix = fixes.isEmpty ? nil : fixes.joined(separator: " ")
    let turnsOn = scheduler.findings.contains(where: \.fixIsTurningOn)
    if check.isOff {
        return Notice(
            kind: .off, title: "Automatic runs are off", lines: ["Jobs run only when you start them."], fix: fix,
            actionTitle: turnsOn ? "Turn on" : nil
        )
    }
    let lines: [String] = switch check.health {
    case .ok: []
    case .off: [check.launchd.isLoaded ? "macOS has automatic runs loaded, but their launch file is gone." : "There is no launch file that starts automatic runs."]
    case .broken(let faults): faults.map { line($0, now: now, words: words) }
    }
    return Notice(
        kind: .broken, title: "Automatic runs are not working", lines: lines + [line(check.launchd)].compactMap { $0 }, fix: fix,
        actionTitle: turnsOn ? "Repair" : nil
    )
}

private func line(_ fault: SchedulerFault, now: Date, words: TimeWords) -> String {
    switch fault {
    case .entryUnreadable: "The launch file that starts automatic runs cannot be read."
    case .programMissing(let path): "The jugi program that automatic runs start is missing: \(path)"
    case .heartbeatStale(nil): "The check that starts jobs on time has not run yet."
    case .heartbeatStale(let last?) where last > now: "The last check that starts jobs on time is dated \(words.text(last)), which is after now."
    case .heartbeatStale(let last?): "The check that starts jobs on time last ran \(words.text(last))."
    case .heartbeatUnwritable(let folder, let problem): "The check that starts jobs on time cannot write to \(folder): \(sentence(problem))"
    case .jobsUnreadable(let folder, let problem): "The check that starts jobs on time cannot read the jobs in \(folder): \(sentence(problem))"
    case .notLoaded: "macOS has not loaded the launch file that starts automatic runs."
    }
}

/// What launchd says about the last check, when `jugi scheduler status` finds a problem in it.
private func line(_ launchd: LaunchdState) -> String? {
    switch launchd {
    case .unknown(let problem): "jugi cannot ask macOS about automatic runs: \(sentence(problem))"
    case .loaded(.exited(EX_CONFIG)?): "macOS could not start the last check that starts jobs on time."
    case .loaded(.exited(Tick.diskFullExitCode)?): "The last check that starts jobs on time stopped because the disk is full."
    case .loaded(.exited(let code)?) where code != 0: "The last check that starts jobs on time ended with exit code \(code)."
    case .loaded(.signal(let signal, let name)?): "Signal \(signal) (\(name)) ended the last check that starts jobs on time."
    case .loaded, .notLoaded: nil
    }
}

extension LaunchdState {
    fileprivate var isLoaded: Bool {
        if case .loaded = self { true } else { false }
    }
}

/// A running row whose job is `stopping` reads Stopping… and offers no Stop run until the run has ended.
private func row(_ entry: JobEntry, now: Date, words: TimeWords, box: BoxChoice?, stopping: Bool) -> Row {
    let mark = mark(entry)
    let line: String
    var block: BlockText?
    switch entry.status {
    case .running(let run):
        line = stopping ? "Stopping…" : runningFor(now.timeIntervalSince(run.startedAt))
    case .paused(let last):
        line = last.map { "Paused · Last run \(outcomeWords($0.outcome))" } ?? "Paused"
    case .needsAttention(let runID, let reason, let endedAt):
        line = "Blocked \(words.text(endedAt)) · " + (entry.job.enabled ? "Runs are on hold" : "Paused")
        block = blockText(reason, run: runID, entry)
    case .idle(let last, let nextFire):
        let next = nextFire.map { "Next run \(words.text($0))" } ?? "No next run"
        line = next + " · " + (last.map { "Last run \(outcomeWords($0.outcome))" } ?? "Not run yet")
    }
    var actions: [RowAction] = switch mark {
    case .attention, .idle, .failed: [.runNow, entry.job.enabled ? .pause : .resume, .edit]
    case .running: (stopping ? [] : [.stopRun]) + [entry.job.enabled ? .pause : .resume, .edit]
    case .paused: [.runNow, .resume, .edit]
    }
    if entry.newestRunWithSession != nil { actions += [.openConversation, .copyCommand] }
    if entry.newestRunNotSkipped != nil { actions.append(.showRunFolder) }
    let lastRun = lastRunText(entry, words: words, box: box, opensByItself: mark == .failed)
    if let lastRun { actions.append(lastRun.isOpen ? .hideWhatWentWrong : .showWhatWentWrong) }
    if mark != .running { actions.append(.delete) }
    return Row(
        id: entry.job.id, name: entry.job.settings.name, mark: mark, line: line, block: block,
        newestRunNotSkipped: entry.newestRunNotSkipped, newestRunWithSession: entry.newestRunWithSession, actions: actions,
        lastRun: lastRun
    )
}

/// The same for a job that needs attention and for a last run that was blocked.
private func blockText(_ block: Block, run: RunID, _ entry: JobEntry) -> BlockText {
    let precheck = block.reason == .precheck
    let command = precheck ? precheckCommand(ran: block.on, now: entry.job.settings.precheck) : nil
    return BlockText(
        headline: headline(block), explanation: precheck ? printed(block.detail, entry.precheckOutput) : block.detail,
        fix: block.fix, command: command?.text, commandIsCurrent: command?.isCurrent ?? false, run: run
    )
}

/// What went wrong in the last run that the line of an idle or paused job names. A running job's line names no last run.
private func lastRunText(_ entry: JobEntry, words: TimeWords, box: BoxChoice?, opensByItself: Bool) -> LastRunText? {
    let last: LastRun
    switch entry.status {
    case .idle(let run?, _), .paused(let run?): last = run
    case .idle(nil, _), .paused(nil), .running, .needsAttention: return nil
    }
    let run = last.runID
    let text: BlockText
    switch last.outcome {
    case .succeeded, .skipped:
        return nil
    case .blocked(let block):
        text = blockText(block, run: run, entry)
    case Runner.interrupted:
        text = BlockText(headline: "Stopped", explanation: stopped, run: run)
    case Outcome.interrupted:
        text = BlockText(headline: "Ended without a result", explanation: noResult, run: run)
    case .failed(let exitCode, let message):
        text = BlockText(headline: exitCode.map { "Failed with exit code \($0)" } ?? "Failed", explanation: message, run: run)
    case .timedOut:
        let minutes = entry.job.settings.timeoutMinutes
        text = BlockText(
            headline: "Timed out",
            explanation: "The run went past the job's time limit, so jugi stopped it. The time limit is \(minutes == 1 ? "1 minute" : "\(minutes) minutes").",
            fix: "To give runs more time, choose Edit… and raise Time limit (minutes) under Advanced.", run: run
        )
    }
    // Such a run ends when it started, because no record says when it stopped.
    let time = (last.outcome == Outcome.interrupted ? "Started " : "Ended ") + words.text(last.endedAt)
    return LastRunText(
        text: text, time: time, offersConversation: entry.newestRunWithSession == run, offersFolder: entry.newestRunNotSkipped == run,
        isOpen: box == .shown || (opensByItself && box != .hidden(run))
    )
}

private let stopped = """
    Something stopped the run before it finished, such as Stop run, jugi stop, the Mac shutting down or restarting, or \
    Control-C in the terminal that started it.
    """

private let noResult = """
    The run stopped without recording how it ended, so jugi does not know what happened. Runs end this way when the Mac loses \
    power, when the disk is full, or when jugi is forced to quit during the run.
    """

extension Snapshot {
    /// The choices of `boxes` that still apply. A box that the person opened stays open while its row has one and while
    /// the job runs, so that the box describes the run when it ends. Any other box would open again by itself at the
    /// next run that goes wrong. A box that the person hid stays hidden while it describes the same run.
    public func keeping(_ boxes: [JobID: BoxChoice]) -> [JobID: BoxChoice] {
        let rows = rows
        return boxes.filter { id, box in
            guard let row = rows.first(where: { $0.id == id }) else { return false }
            return switch box {
            case .shown: row.lastRun != nil || row.mark == .running
            case .hidden(let run): row.lastRun?.text.run == run
            }
        }
    }
}

private func mark(_ entry: JobEntry) -> Mark {
    switch entry.status {
    case .needsAttention: .attention
    case .running: .running
    case .idle(let last?, _) where last.outcome.isFailure && last.endedAt > entry.job.armedAt: .failed
    case .idle: .idle
    case .paused: .paused
    }
}

extension Outcome {
    /// Failed or timed out. Something outside the job ended a run that was stopped or that ended without a result.
    fileprivate var isFailure: Bool {
        switch self {
        case Runner.interrupted, Outcome.interrupted: false
        case .failed, .timedOut: true
        case .succeeded, .blocked, .skipped: false
        }
    }
}

extension Arrangement {
    /// The arrangement with each job of `entries` that it does not hold yet added after the jobs under the heading that
    /// the job requested, or after the jobs above the first heading when the arrangement has no such heading, in the
    /// automatic order among such jobs. So with nothing arranged, every job is in the automatic order.
    func holding(_ entries: [JobEntry]) -> Arrangement {
        let held = Set(jobs)
        let added = entries.filter { !held.contains($0.job.id) }.sorted(by: order)
        return added.reduce(self) { $0.adding($1.job.id, under: $1.requestedHeading) }
    }
}

/// The automatic order: jobs that need attention, running jobs, waiting jobs by their next run, then paused jobs.
private func order(_ a: JobEntry, _ b: JobEntry) -> Bool {
    func rank(_ entry: JobEntry) -> Int {
        switch mark(entry) {
        case .attention: 0
        case .running: 1
        case .idle, .failed: 2
        case .paused: 3
        }
    }
    if rank(a) != rank(b) { return rank(a) < rank(b) }
    if case .idle(_, let nextA) = a.status, case .idle(_, let nextB) = b.status, nextA != nextB {
        return (nextA ?? .distantFuture) < (nextB ?? .distantFuture)
    }
    switch a.job.settings.name.compare(b.job.settings.name, options: [.caseInsensitive, .numeric]) {
    case .orderedAscending: return true
    case .orderedDescending: return false
    case .orderedSame: return a.job.id < b.job.id
    }
}

private func runningFor(_ seconds: TimeInterval) -> String {
    let minutes = max(0, Int(seconds)) / 60
    if minutes == 0 { return "Running for less than a minute" }
    if minutes < 60 { return "Running for \(minutes) min" }
    return "Running for \(minutes / 60) h \(minutes % 60) min"
}

private func outcomeWords(_ outcome: Outcome) -> String {
    switch outcome {
    case .succeeded: "succeeded"
    case Runner.interrupted: "was stopped"
    case Outcome.interrupted: "ended without a result"
    case .failed(let exitCode?, _): "failed (exit code \(exitCode))"
    case .failed(nil, _): "failed"
    case .timedOut: "timed out"
    case .blocked: "was blocked"
    case .skipped: "was skipped"
    }
}

/// What a precheck that blocked a run printed. The block's detail is the last line of it, or jugi's own words when the
/// precheck printed nothing or ran out of time, and then those words come first.
private func printed(_ detail: String, _ output: String?) -> String {
    guard let output else { return detail }
    let last = output.split(whereSeparator: \.isNewline).last?.trimmingCharacters(in: .whitespaces)
    return last == detail ? output : detail + "\n" + output
}

/// A precheck block's `on` is `platformName` of the command that ran: its words cut to 80 characters, or
/// `Block.unknownPlatform`.
private func precheckCommand(ran: String, now: String?) -> (text: String, isCurrent: Bool)? {
    guard ran != Block.unknownPlatform, ran.count < 80 else { return now.map { ($0, true) } }
    if let now, now.split(whereSeparator: \.isWhitespace).joined(separator: " ") == ran { return (now, false) }
    return (ran, false)
}

/// A precheck's `on` is its command, which the open row shows whole instead.
private func headline(_ block: Block) -> String {
    let named = block.on != Block.unknownPlatform
    return switch block.reason {
    case .authentication: named ? "\(block.on): login needed" : "Login needed"
    case .permission: named ? "\(block.on): permission needed" : "Permission needed"
    case .precheck: "Precheck failed"
    case .other: named ? "Blocked by \(block.on)" : "Blocked"
    }
}

struct TimeWords {
    private let now: Date
    private let calendar: Calendar
    private let clock: DateFormatter
    private let weekday: DateFormatter
    private let day: DateFormatter
    private let dayInYear: DateFormatter

    init(now: Date, calendar: Calendar) {
        func formatter(_ pattern: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = pattern
            return formatter
        }
        self.now = now
        self.calendar = calendar
        clock = formatter("HH:mm")
        weekday = formatter("EEE")
        day = formatter("MMM d")
        dayInYear = formatter("MMM d, yyyy")
    }

    func text(_ date: Date) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let time = clock.string(from: date)
        switch days {
        case 0: return "today \(time)"
        case 1: return "tomorrow \(time)"
        case -1: return "yesterday \(time)"
        case -6...6: return "\(weekday.string(from: date)) \(time)"
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            return "\((sameYear ? day : dayInYear).string(from: date)) \(time)"
        }
    }
}
