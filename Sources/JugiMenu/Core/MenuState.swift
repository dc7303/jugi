import Foundation
import JugiCore

extension Store {
    /// `launchd` is launchd's answer about this home's entry, which takes a process to ask, or nil before it is known.
    /// An answer about other files than those there now, as after `jugi scheduler on` or `off`, may be from before the
    /// change, so the state keeps `shown`, the scheduler's report before, and says to ask launchd again.
    /// With `before`, a job whose runs folder changed too recently for a listing of it to be kept keeps its entry from
    /// `before`, and `settles` says when to read the state again to read that folder once. The terminal apps are looked
    /// for again each time, so that the menu follows an app that was installed or deleted, and a choice made elsewhere.
    public func menuState(
        userHome: URL, now: Date, calendar: Calendar, launchd: LaunchdAnswer?, terminals: TerminalLookup, shown: SchedulerReport? = nil,
        before: MenuState? = nil
    ) -> MenuState {
        let terminals = terminals.now()
        var entries: [JobEntry] = []
        var problems: [String] = []
        var settles: Date?
        do {
            for id in try jobIDs() {
                if let entry = before?.entries.first(where: { $0.job.id == id }), let settle = runsFolderSettles(of: id, now: now) {
                    entries.append(entry)
                    settles = min(settles ?? settle, settle)
                    continue
                }
                do {
                    let job = try loadJob(id)
                    let status = try status(of: job, now: now, calendar: calendar)
                    let recent = try recentRuns(of: id)
                    var printed: String?
                    if let blocked = status.blockedRun, blocked.block.reason == .precheck {
                        printed = logWasDeleted(.precheck, in: blocked.run, of: id)
                            ? "jugi deleted the rest of what the precheck printed when it passed the days that the job kept logs."
                            : end(of: url(of: .precheck, in: blocked.run, of: id), recorded: blocked.block.detail)
                    }
                    entries.append(JobEntry(
                        job: job, status: status, newestRunNotSkipped: recent.notSkipped, newestRunWithSession: recent.withSession,
                        precheckOutput: printed, requestedHeading: requestedHeading(of: id)
                    ))
                } catch {
                    problems.append(String(describing: error))
                }
            }
        } catch {
            problems.append(String(describing: error))
        }
        guard let launchd else { return MenuState(entries: entries, problems: problems, scheduler: nil, terminals: terminals, settles: settles) }
        let check = schedulerCheck(userHome: userHome, now: now, launchd: launchd.state)
        // Read after the check, so that files that changed while it read them do not pass.
        guard entryFiles(userHome: userHome) == launchd.files else {
            return MenuState(entries: entries, problems: problems, scheduler: shown, terminals: terminals, settles: settles, answerIsOld: true)
        }
        let findings = check.findings(store: self, userHome: userHome, now: now, calendar: calendar, command: "scheduler status")
        return MenuState(
            entries: entries, problems: problems, scheduler: SchedulerReport(check: check, findings: findings), terminals: terminals, settles: settles
        )
    }

    /// Asks launchd about this home's entry as `jugi scheduler status` does, and waits for launchctl.
    public func askLaunchd(userHome: URL, launchctl: any Launchctl) -> LaunchdAnswer {
        let files = entryFiles(userHome: userHome)
        return LaunchdAnswer(state: launchctl.state(LaunchdEntry.label(home: home, userHome: userHome)), files: files)
    }

    private func entryFiles(userHome: URL) -> EntryFiles {
        EntryFiles(entryFile: try? Data(contentsOf: LaunchdEntry.file(home: home, userHome: userHome)), heartbeatEntry: heartbeatRecord()?.entry)
    }

    private func recentRuns(of id: JobID) throws -> (notSkipped: RunID?, withSession: RunID?) {
        var notSkipped: RunID?
        var withSession: RunID?
        for runID in try runIDs(of: id).reversed().prefix(newestRunsRead) {
            // Passing over a record that cannot be read is safe: status(of:) throws for the runs that count.
            guard let run = try? loadRun(runID, of: id) else { continue }
            if notSkipped == nil, !run.isSkip { notSkipped = runID }
            if withSession == nil, run.sessionID != nil { withSession = runID }
            if notSkipped != nil, withSession != nil { break }
        }
        return (notSkipped, withSession)
    }
}

private let newestRunsRead = 20

/// The end of a file a process printed to, made plain as the run's record is, without blank lines at either end, or nil
/// when it holds only blanks, cannot be read, or adds nothing to `recorded`, the block's detail. A longer file gives its
/// last `printedRead` bytes from the first whole line in them, after a line with "…". When no whole line in them holds
/// more than blanks, they may start inside an escape sequence, so the last line is read as the runner reads it.
private func end(of file: URL, recorded: String) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    guard let size = try? handle.seekToEnd(), (try? handle.seek(toOffset: size > printedRead ? size - printedRead : 0)) != nil,
          let data = try? handle.readToEnd()
    else { return nil }
    let cut = size > printedRead
    let lines: Data? = cut ? data.firstIndex(of: UInt8(ascii: "\n")).map { data[($0 + 1)...] } : data
    let text = lines.map { plainText(String(decoding: $0, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    if !text.isEmpty { return cut ? "…\n" + text : text }
    guard cut else { return nil }
    let line = lastLine(of: file)
    guard !line.isEmpty, line != recorded else { return nil }
    return "…\n" + String(decoding: line.utf8.suffix(Int(printedRead)).drop { $0 & 0xC0 == 0x80 }, as: UTF8.self)
}

private let printedRead: UInt64 = 4096

extension Run {
    fileprivate var isSkip: Bool {
        if case .skipped? = outcome { true } else { false }
    }
}

extension JobStatus {
    /// The run that the job needs attention for, or a last run that was blocked, which the row explains.
    fileprivate var blockedRun: (run: RunID, block: Block)? {
        switch self {
        case .needsAttention(let run, let block, _): (run, block)
        case .idle(let last?, _), .paused(let last?): if case .blocked(let block) = last.outcome { (last.runID, block) } else { nil }
        case .idle(nil, _), .paused(nil), .running: nil
        }
    }
}

public struct JobEntry: Equatable, Sendable {
    public var job: Job
    public var status: JobStatus
    public var newestRunNotSkipped: RunID?
    public var newestRunWithSession: RunID?
    /// The end of what the precheck printed, when a precheck blocked the run that the job needs attention for or its last run.
    public var precheckOutput: String?
    /// The heading that the job's `place.json` names, which places the job until the arrangement holds it.
    public var requestedHeading: HeadingID?

    public init(
        job: Job, status: JobStatus, newestRunNotSkipped: RunID?, newestRunWithSession: RunID?, precheckOutput: String? = nil,
        requestedHeading: HeadingID? = nil
    ) {
        self.job = job
        self.status = status
        self.newestRunNotSkipped = newestRunNotSkipped
        self.newestRunWithSession = newestRunWithSession
        self.precheckOutput = precheckOutput
        self.requestedHeading = requestedHeading
    }
}

public struct MenuState: Equatable, Sendable {
    public var entries: [JobEntry]
    public var problems: [String]
    /// What `jugi scheduler status` would say, or nil before launchd has answered.
    public var scheduler: SchedulerReport?
    public var terminals: Terminals
    /// When the first of the runs folders of the jobs whose entries came from an earlier state will have settled.
    public var settles: Date?
    /// launchd's answer is about other files than those there now, so `scheduler` is the report from before.
    public var answerIsOld: Bool

    public init(
        entries: [JobEntry], problems: [String], scheduler: SchedulerReport?, terminals: Terminals, settles: Date? = nil, answerIsOld: Bool = false
    ) {
        self.entries = entries
        self.problems = problems
        self.scheduler = scheduler
        self.terminals = terminals
        self.settles = settles
        self.answerIsOld = answerIsOld
    }
}

/// launchd's answer about a home's entry, with what the files said about the entry before launchctl was asked.
public struct LaunchdAnswer: Equatable, Sendable {
    public var state: LaunchdState
    fileprivate var files: EntryFiles
}

/// The entry file, which `jugi scheduler on` writes with a new id and `off` deletes, and the entry that the heartbeat names.
private struct EntryFiles: Equatable, Sendable {
    var entryFile: Data?
    var heartbeatEntry: String?
}

/// The check of `jugi scheduler status` with the problems and fixes that it prints.
public struct SchedulerReport: Equatable, Sendable {
    public var check: SchedulerCheck
    public var findings: [Finding]

    public init(check: SchedulerCheck, findings: [Finding]) {
        self.check = check
        self.findings = findings
    }
}
