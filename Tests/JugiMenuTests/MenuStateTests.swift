import Foundation
import JugiCore
import JugiMenuCore
import Testing

private let addedAt = utc("2026-12-08T09:00:00Z")
private let now = utc("2026-12-09T09:30:00Z")

private struct Home {
    let folder: URL
    var store: Store { Store(home: folder.appending(component: "home", directoryHint: .isDirectory)) }
    var userHome: URL { folder.appending(component: "user", directoryHint: .isDirectory) }
    var terminals: TerminalLookup { FakeMac(in: folder, handler: nil).terminals(userHome: userHome) }

    @discardableResult
    func add(_ id: String, name: String) throws -> JobID {
        let id = try JobID(id)
        let settings = JobSettings(name: name, schedule: .daily(at: try TimeOfDay(parsing: "10:00")), cwd: folder.path)
        _ = try store.addJob(id, settings: settings, prompt: "Summarize yesterday.", now: addedAt, calendar: utcCalendar)
        return id
    }

    @discardableResult
    func run(_ job: JobID, at minute: Int, _ outcome: Outcome, session: String? = nil, agent: Agent = .claude) throws -> RunID {
        let start = addedAt.addingTimeInterval(Double(minute) * 60)
        let id = RunID.manual(startedAt: start)
        #expect(try store.claimRun(id, of: job) == .claimed)
        try store.saveRun(record(id, of: job, startedAt: start, outcome, session: session, agent: agent))
        return id
    }

    /// Writes the record again, as `saveRun` does but without waiting for the disk, for a test that does it many times.
    func rewrite(_ id: RunID, of job: JobID, at minute: Int, _ outcome: Outcome) throws {
        let run = record(id, of: job, startedAt: addedAt.addingTimeInterval(Double(minute) * 60), outcome)
        try write(run.json.serialized(expandedLevels: 1) + "\n", to: store.runFolder(id, of: job).appending(component: "run.json"))
    }

    private func record(
        _ id: RunID, of job: JobID, startedAt start: Date, _ outcome: Outcome, session: String? = nil, agent: Agent = .claude
    ) -> Run {
        Run(
            id: id, jobID: job, trigger: .manual, startedAt: start, ending: .init(at: start.addingTimeInterval(60), outcome: outcome),
            agent: agent, sessionID: session
        )
    }

    func state(launchd: LaunchdState? = .notLoaded) -> MenuState {
        state(answer: launchd.map(answer))
    }

    func state(answer: LaunchdAnswer?, shown: MenuState? = nil) -> MenuState {
        store.menuState(userHome: userHome, now: now, calendar: utcCalendar, launchd: answer, terminals: terminals, shown: shown?.scheduler)
    }

    func answer(_ state: LaunchdState) -> LaunchdAnswer {
        store.askLaunchd(userHome: userHome, launchctl: StandInLaunchctl { state })
    }

    /// What `jugi scheduler on` leaves: an entry file with a new id, and the heartbeat of its first check.
    func turnOn(entry id: String) throws {
        let entry = LaunchdEntry(home: store.home, userHome: userHome, program: "/bin/sh", id: id)
        try write(String(decoding: entry.propertyList, as: UTF8.self), to: LaunchdEntry.file(home: store.home, userHome: userHome))
        try store.writeHeartbeat(now: now, entry: id)
    }
}

/// Stands in for launchctl: gives `answer`'s state for every label, and loads and unloads nothing.
private struct StandInLaunchctl: Launchctl {
    let answer: () -> LaunchdState

    func bootstrap(_ file: URL) throws {}
    func bootout(_ label: String) throws -> Bool { false }
    func state(_ label: String) -> LaunchdState { answer() }
}

private let utcCalendar = calendar("UTC")
private let succeeded = Outcome.succeeded(summary: "Posted the report.")

@Test func aJobAddedUnderAHeadingShowsAtTheEndOfTheJobsUnderIt() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let held = try home.add("cost-report", name: "Cost report")
        let sre = HeadingID("sre")!
        try home.store.saveArrangement(Arrangement(headings: [Heading(id: sre, name: "SRE", jobs: [held])]))
        let settings = JobSettings(name: "Daily report", schedule: .daily(at: try TimeOfDay(parsing: "10:00")), cwd: folder.path)
        let added = try JobID("daily-report")
        _ = try home.store.addJob(added, settings: settings, prompt: "Summarize yesterday.", under: sre, now: addedAt, calendar: utcCalendar)
        try home.add("loose", name: "Loose")

        let state = home.state()
        #expect(state.entries.map(\.requestedHeading) == [nil, sre, nil])
        let shown = makeSnapshot(state, now: now, calendar: utcCalendar, kept: home.store.readArrangement())
        #expect(shown.loose.map(\.id.rawValue) == ["loose"])
        #expect(shown.groups.map { $0.rows.map(\.id) } == [[held, added]])
    }
}

@Test func aJobThatAPrecheckBlockedComesWithWhatThePrecheckPrinted() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let login = try home.add("daily-report", name: "Daily report")
        let precheck = try home.add("gh-check", name: "GitHub check")
        // Only a precheck's block reads precheck.log, so the login block does not show this file.
        let loginRun = try home.run(login, at: 30, .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "gh auth login")))
        try write("not shown", to: home.store.url(of: .precheck, in: loginRun, of: login))
        let precheckRun = try home.run(precheck, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: "- Run gh auth login")))
        try write("\n  github.com\n  X Failed to log in\n  - Run gh auth login\n\n", to: home.store.url(of: .precheck, in: precheckRun, of: precheck))

        #expect(home.state().entries.map(\.precheckOutput) == [nil, "github.com\n  X Failed to log in\n  - Run gh auth login"])
    }
}

/// Retention keeps the precheck.log of the run that a job needs attention for, but a block can count again after its log
/// went, as when the clock was set back and the job was resumed. The panel then says what happened to the rest, without
/// the job's days, which may have changed since.
@Test func aPrecheckBlockWhoseLogRetentionDeletedSaysSoUnderTheLineThatTheRecordKeeps() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("gh-check", name: "GitHub check")
        let run = try home.run(id, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: "- Run gh auth login")))
        try write("github.com\n  X Failed to log in\n  - Run gh auth login\n", to: home.store.url(of: .precheck, in: run, of: id))
        try home.store.deleteLogs(of: run, of: id)

        let deleted = "jugi deleted the rest of what the precheck printed when it passed the days that the job kept logs."
        let state = home.state()
        #expect(state.entries.first?.precheckOutput == deleted)
        let row = try #require(makeSnapshot(state, now: now, calendar: utcCalendar).rows.first)
        #expect(row.block?.explanation == "- Run gh auth login\n" + deleted)
    }
}

/// A pause or a resume clears the hold, and the row's box of what went wrong in the last run then says what the precheck
/// printed, as the box of a job that needs attention does. Only a precheck's block reads precheck.log.
@Test(arguments: [false, true])
func aLastRunThatAPrecheckBlockedComesWithWhatThePrecheckPrintedAfterAPauseOrAResume(_ resumed: Bool) throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let precheck = try home.add("gh-check", name: "GitHub check")
        let login = try home.add("daily-report", name: "Daily report")
        let failed = try home.add("nightly", name: "Nightly")
        let precheckRun = try home.run(precheck, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: "- Run gh auth login")))
        try write("github.com\n  X Failed to log in\n  - Run gh auth login\n", to: home.store.url(of: .precheck, in: precheckRun, of: precheck))
        let loginRun = try home.run(login, at: 30, .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "gh auth login")))
        try write("not shown", to: home.store.url(of: .precheck, in: loginRun, of: login))
        let failedRun = try home.run(failed, at: 30, .failed(exitCode: 1, message: "crashed"))
        try write("not shown", to: home.store.url(of: .precheck, in: failedRun, of: failed))
        for id in [precheck, login] {
            _ = try resumed ? home.store.resumeJob(id, now: now) : home.store.pauseJob(id, now: now)
        }

        let state = home.state()
        #expect(state.entries.map(\.precheckOutput) == [nil, precheckPrinted, nil])
        let rows = makeSnapshot(state, now: now, calendar: utcCalendar).rows
        #expect(rows.allSatisfy { $0.block == nil })
        #expect(rows.first { $0.id == precheck }?.lastRun?.text.explanation == precheckPrinted)
    }
}

private let precheckPrinted = "github.com\n  X Failed to log in\n  - Run gh auth login"

/// Retention deletes the logs of a run that no job needs attention for once the job's logDays pass, which is the usual
/// end of a last run's precheck.log.
@Test func aLastRunWhosePrecheckLogRetentionDeletedSaysSoUnderTheLineThatTheRecordKeeps() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("gh-check", name: "GitHub check")
        let run = try home.run(id, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: "- Run gh auth login")))
        try write("github.com\n  X Failed to log in\n  - Run gh auth login\n", to: home.store.url(of: .precheck, in: run, of: id))
        _ = try home.store.pauseJob(id, now: now)
        try home.store.deleteLogs(of: run, of: id)

        let row = try #require(makeSnapshot(home.state(), now: now, calendar: utcCalendar).rows.first)
        #expect(row.lastRun?.text.explanation == """
            - Run gh auth login
            jugi deleted the rest of what the precheck printed when it passed the days that the job kept logs.
            """)
    }
}

/// A precheck that colours its words, rings the bell, and turns text around, as `plainText` cleans it for `jugi show`.
private let colouredStatus = "\u{1B}[1mgithub.com\u{1B}[0m\n  \u{1B}[31mX\u{1B}[0m Failed to log in\u{07}\n  - Run \u{202E}gh auth login\n"
private let colouredStatusShown = "github.com\n  X Failed to log in\u{FFFD}\n  - Run \u{FFFD}gh auth login"

private func expectPlain(_ text: String?, sourceLocation: SourceLocation = #_sourceLocation) {
    for control in ["\u{1B}", "\u{07}", "\u{202E}"] {
        #expect(text?.contains(control) == false, "\(text ?? "nil") holds \(control.unicodeScalars.first!.escaped(asASCII: true))", sourceLocation: sourceLocation)
    }
}

@Test func whatAPrecheckPrintedReachesThePanelAsPlainTextWithEachLineOnce() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("gh-check", name: "GitHub check")
        // The runner records the last line that is not blank, and a run's record keeps it plain.
        let run = try home.run(id, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: "- Run \u{202E}gh auth login")))
        try write(colouredStatus, to: home.store.url(of: .precheck, in: run, of: id))

        let state = home.state()
        expectPlain(state.entries.first?.precheckOutput)
        let row = try #require(makeSnapshot(state, now: now, calendar: utcCalendar).rows.first)
        #expect(row.block?.explanation == colouredStatusShown)
    }
}

@Test func aRecordWrittenBeforeBlocksHadAFixShowsWhatThePrecheckPrintedPlainAndOnce() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("gh-check", name: "GitHub check")
        let run = RunID("20261208T093000Z-a1b2")!
        #expect(try home.store.claimRun(run, of: id) == .claimed)
        // As the runner wrote it then: the last line as the precheck printed it, and no fix.
        try write("""
            {"schemaVersion": 1, "id": "\(run)", "jobId": "\(id)", "trigger": "manual", "scheduledFor": null, \
            "startedAt": "2026-12-08T09:30:00Z", "endedAt": "2026-12-08T09:31:00Z", "pid": 4242, "outcome": {"kind": "blocked", \
            "reason": "precheck", "on": "gh auth status", "detail": "- Run \\u202egh auth login"}, "agent": "claude", "model": null, \
            "effort": null, "sessionId": null, "costUSD": null}
            """, to: home.store.runFolder(run, of: id).appending(component: "run.json"))
        try write(colouredStatus, to: home.store.url(of: .precheck, in: run, of: id))

        let block = try #require(makeSnapshot(home.state(), now: now, calendar: utcCalendar).rows.first?.block)
        #expect(block.explanation == colouredStatusShown)
        #expect(block.fix == nil)
    }
}

struct LongOutputCase: CustomTestStringConvertible, Sendable {
    let name: String
    let printed: String
    let shown: String

    var testDescription: String { name }
}

private let numbered = (1...400).map { "Line \($0) that the precheck printed." }

private let longOutputCases: [LongOutputCase] = [
    // 14,292 bytes: the last 4,096 start in the middle of line 287, so the text starts at line 288.
    LongOutputCase(name: "lines", printed: numbered.joined(separator: "\n") + "\n", shown: "…\n" + numbered[287...].joined(separator: "\n")),
    // 10,000 characters of 3 bytes: the last 4,096 bytes start in the middle of one, so the text starts at the next.
    LongOutputCase(name: "one line", printed: String(repeating: "가", count: 10_000), shown: "…\n" + String(repeating: "가", count: 1_365)),
    LongOutputCase(name: "only blanks", printed: String(repeating: " \n", count: 4_000), shown: ""),
]

@Test(arguments: longOutputCases)
func aLongPrecheckOutputGivesItsLast4096BytesFromTheFirstWholeLineInThem(_ test: LongOutputCase) throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("gh-check", name: "GitHub check")
        let run = try home.run(id, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: "Line 400 that the precheck printed.")))
        try write(test.printed, to: home.store.url(of: .precheck, in: run, of: id))

        #expect(home.state().entries.first?.precheckOutput == (test.shown.isEmpty ? nil : test.shown))
    }
}

struct LongLastLineCase: CustomTestStringConvertible, Sendable {
    let line: String
    let lineBreak: Bool

    var testDescription: String { "\(line.utf8.count) bytes of \(line.prefix(1))\(lineBreak ? " and a line break" : "")" }
}

@Test(arguments: [String(repeating: "x", count: 5_000), String(repeating: "가", count: 2_000)].flatMap { line in
    [true, false].map { LongLastLineCase(line: line, lineBreak: $0) }
})
func aLastLineLongerThanTheEndThatIsReadIsShownOnce(_ test: LongLastLineCase) throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("gh-check", name: "GitHub check")
        let run = try home.run(id, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: test.line)))
        try write("Checking github.com\n" + test.line + (test.lineBreak ? "\n" : ""), to: home.store.url(of: .precheck, in: run, of: id))

        let row = try #require(makeSnapshot(home.state(), now: now, calendar: utcCalendar).rows.first)
        #expect(row.block?.explanation == test.line)
    }
}

/// An escape sequence of each length from 2 to 24 bytes in each form that `plainText` removes, and a long hyperlink.
private let removedSequences: [String] = (2...24).flatMap { length in
    let introducer = ["]", "P", "X", "^", "_"][length % 5]
    return [
        "\u{1B}" + String(repeating: "(", count: length - 2) + "B",
        length >= 3 ? "\u{1B}[" + String(repeating: "1", count: length - 3) + "m" : nil,
        length >= 4 ? "\u{1B}[" + String(repeating: "1", count: length - 4) + " q" : nil,
        length >= 3 ? "\u{1B}" + introducer + String(repeating: "t", count: length - 3) + "\u{07}" : nil,
        length >= 4 ? "\u{1B}" + introducer + String(repeating: "t", count: length - 4) + "\u{1B}\\" : nil,
    ].compactMap { $0 }
} + ["\u{1B}]8;;https://example.com/" + String(repeating: "a", count: 300) + "\u{1B}\\"]

/// What a precheck printed when the 4,096 bytes that the app reads start `offset` bytes into `sequence`, and its last line
/// as the run records it.
private func straddled(_ sequence: String, at offset: Int) -> (line: String, printed: String) {
    let after = String(repeating: "y", count: 4_096 - sequence.utf8.count + offset)
    return (String(repeating: "x", count: 100) + after, "first line\n" + String(repeating: "x", count: 100) + sequence + after)
}

@Test(arguments: removedSequences)
func aLastLineThatTheEndThatIsReadCutsInsideAnEscapeSequenceIsShownOnce(_ sequence: String) throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("gh-check", name: "GitHub check")
        let run = try home.run(id, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: "")))
        for offset in 0...sequence.utf8.count {
            let (line, printed) = straddled(sequence, at: offset)
            try home.rewrite(run, of: id, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: line)))
            try write(printed, to: home.store.url(of: .precheck, in: run, of: id))

            let explanation = makeSnapshot(home.state(), now: now, calendar: utcCalendar).rows.first?.block?.explanation
            #expect(explanation == line, "cut \(offset) bytes in")
        }
    }
}

@Test func aPrecheckThatRanOutOfTimeInALongLineShowsTheEndOfThatLinePlain() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("gh-check", name: "GitHub check")
        let ranOut = "The precheck did not finish within 2 minutes."
        let run = try home.run(id, at: 30, .blocked(Block(reason: .precheck, on: "gh auth status", detail: ranOut)))
        for sequence in ["\u{1B}[31m", "\u{1B}]0;title\u{07}"] {
            for offset in 0...sequence.utf8.count {
                for ending in ["", "\n"] {
                    let (line, printed) = straddled(sequence, at: offset)
                    try write(printed + ending, to: home.store.url(of: .precheck, in: run, of: id))

                    let explanation = makeSnapshot(home.state(), now: now, calendar: utcCalendar).rows.first?.block?.explanation
                    #expect(explanation == ranOut + "\n…\n" + line.suffix(4_096), "\(sequence.debugDescription) cut \(offset) bytes in")
                }
            }
        }
    }
}

@Test func aJobWhoseRunsFolderJustChangedKeepsItsEntryUntilTheFolderSettles() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("gh-check", name: "GitHub check")
        let other = try home.add("daily-report", name: "Daily report")
        try home.run(id, at: 30, succeeded)
        let first = home.state()
        let blocked = try home.run(id, at: 40, .blocked(Block(reason: .precheck, on: "gh auth status", detail: "- Run gh auth login")))
        try home.run(other, at: 40, succeeded)
        var info = stat()
        #expect(stat(home.store.runFolder(blocked, of: id).deletingLastPathComponent().path, &info) == 0)
        let changed = Date(timeIntervalSince1970: Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9)
        func state(after seconds: TimeInterval, before: MenuState?) -> MenuState {
            home.store.menuState(
                userHome: home.userHome, now: changed.addingTimeInterval(seconds), calendar: utcCalendar, launchd: home.answer(.notLoaded),
                terminals: home.terminals, before: before
            )
        }

        let early = state(after: 0.1, before: first)
        #expect(early.entries == first.entries)
        #expect(abs(try #require(early.settles).timeIntervalSince(changed) - 0.2) < 0.001)
        let settled = state(after: 0.3, before: early)
        #expect(settled.settles == nil)
        #expect(settled.entries.map(\.job.id) == [other, id])
        #expect(settled.entries.last?.status == .needsAttention(
            runID: blocked, block: Block(reason: .precheck, on: "gh auth status", detail: "- Run gh auth login"),
            endedAt: addedAt.addingTimeInterval(41 * 60)
        ))
        #expect(state(after: 0.1, before: nil) == settled, "without an earlier state, every job is read")
    }
}

@Test func aJobThatCannotBeReadBecomesAProblemAndTheOtherJobsAreStillRead() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        try home.add("daily-report", name: "Daily report")
        let unreadable = home.store.home.appending(path: "jobs/broken/job.json")
        try write("{ not json", to: unreadable)

        let state = home.state()
        #expect(state.entries.map(\.job.id.rawValue) == ["daily-report"])
        #expect(state.problems.count == 1)
        #expect(state.problems.first?.contains(unreadable.path) == true)
    }
}

@Test func eachJobComesWithItsStatusAndTheSchedulerHealthComesAlong() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("daily-report", name: "Daily report")
        let ran = try home.run(id, at: 30, succeeded)

        let state = home.state()
        #expect(state.entries.map(\.status) == [
            .idle(last: LastRun(runID: ran, outcome: succeeded, endedAt: addedAt.addingTimeInterval(31 * 60)), nextFire: utc("2026-12-09T10:00:00Z")),
        ])
        #expect(state.scheduler?.check.isOff == true)
        #expect(state.problems.isEmpty)
    }
}

@Test func theSchedulerIsCheckedAsJugiSchedulerStatusChecksItWithLaunchdsAnswer() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        try home.add("daily-report", name: "Daily report")
        let entry = LaunchdEntry(home: home.store.home, userHome: home.userHome, program: "/bin/sh", id: "entry-1")
        try write(String(decoding: entry.propertyList, as: UTF8.self), to: LaunchdEntry.file(home: home.store.home, userHome: home.userHome))
        try home.store.writeHeartbeat(now: now, entry: "entry-1")

        #expect(home.state(launchd: nil).scheduler == nil, "nothing is said before launchd answers")
        for launchd in [LaunchdState.loaded(lastEnd: .exited(0)), .loaded(lastEnd: .exited(Tick.diskFullExitCode)), .notLoaded] {
            let check = home.store.schedulerCheck(userHome: home.userHome, now: now, launchd: launchd)
            let findings = check.findings(store: home.store, userHome: home.userHome, now: now, calendar: utcCalendar, command: "scheduler status")
            #expect(home.state(launchd: launchd).scheduler == SchedulerReport(check: check, findings: findings))
        }
        // The files alone are healthy, so only launchd's answer tells that the last check ended on a full disk.
        let fullDisk = try #require(home.state(launchd: .loaded(lastEnd: .exited(Tick.diskFullExitCode))).scheduler)
        let diskFull = makeSnapshot(home.state(launchd: fullDisk.check.launchd), now: now, calendar: utcCalendar)
        #expect(diskFull.look == .attention)
        #expect(fullDisk.findings.count == 1)
        #expect(diskFull.notice?.fix == fullDisk.findings.first?.fix)
        #expect(diskFull.notice?.actionTitle == nil)
        let notLoaded = makeSnapshot(home.state(launchd: .notLoaded), now: now, calendar: utcCalendar)
        #expect(notLoaded.notice?.lines == ["macOS has not loaded the launch file that starts automatic runs."])
        #expect(notLoaded.notice?.actionTitle == "Repair")
    }
}

@Test func theSchedulerShowsWhatItShowedBeforeUntilLaunchdAnswersAboutTheEntryThatTheFilesName() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        try home.add("daily-report", name: "Daily report")
        let notLoaded = home.answer(.notLoaded)
        let off = home.state(answer: notLoaded)
        #expect(off.scheduler?.check.isOff == true)

        // jugi scheduler on wrote the entry, and its first check the heartbeat, before launchd's next answer.
        try home.turnOn(entry: "entry-1")
        let turningOn = home.state(answer: notLoaded, shown: off)
        #expect(turningOn.scheduler == off.scheduler)
        #expect(turningOn.answerIsOld)
        let loaded = home.answer(.loaded(lastEnd: nil))
        let on = home.state(answer: loaded, shown: turningOn)
        #expect(on.scheduler?.check.passed == true)
        #expect(!on.answerIsOld)

        // A heartbeat that names another entry, as after a jugi scheduler on whose entry file the app did not see change.
        try home.store.writeHeartbeat(now: now, entry: "entry-2")
        #expect(home.state(answer: loaded, shown: on).answerIsOld)
        let loadedAgain = home.answer(.loaded(lastEnd: nil))

        // jugi scheduler off removed the entry.
        try FileManager.default.removeItem(at: LaunchdEntry.file(home: home.store.home, userHome: home.userHome))
        let turningOff = home.state(answer: loadedAgain, shown: on)
        #expect(turningOff.scheduler == on.scheduler)
        #expect(turningOff.answerIsOld)
        #expect(makeSnapshot(turningOff, now: now, calendar: utcCalendar).look == .normal)
        #expect(home.state(answer: home.answer(.notLoaded), shown: turningOff).scheduler?.check.isOff == true)
    }
}

@Test func anAnswerThatLaunchctlGaveWhileTheEntryChangedIsAskedAgain() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        try home.add("daily-report", name: "Daily report")
        let off = home.state(answer: home.answer(.notLoaded))

        // A launchctl that answers only after jugi scheduler on has changed the files, as one that takes seconds does.
        let late = home.store.askLaunchd(userHome: home.userHome, launchctl: StandInLaunchctl {
            try? home.turnOn(entry: "entry-1")
            return .notLoaded
        })
        let state = home.state(answer: late, shown: off)
        #expect(state.answerIsOld)
        #expect(makeSnapshot(state, now: now, calendar: utcCalendar).notice == makeSnapshot(off, now: now, calendar: utcCalendar).notice)
    }
}

@Test func theLastRunIsTheNewestRunThatWasNotSkipped() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("daily-report", name: "Daily report")
        #expect(home.state().entries.first?.newestRunNotSkipped == nil)

        try home.run(id, at: 10, succeeded)
        let blocked = try home.run(id, at: 20, .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "gh auth login")))
        try home.run(id, at: 30, .skipped(.overlap))
        try home.run(id, at: 40, .skipped(.stale))
        #expect(home.state().entries.first?.newestRunNotSkipped == blocked)
    }
}

@Test func theConversationIsTheNewestRunWithASessionID() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("daily-report", name: "Daily report")
        try home.run(id, at: 10, succeeded, session: "session-1")
        let reopenable = try home.run(id, at: 20, succeeded, session: "session-2")
        let latest = try home.run(id, at: 30, .blocked(Block(reason: .authentication, on: "Claude Code login", detail: "Log in.")))

        let entry = try #require(home.state().entries.first)
        #expect(entry.newestRunWithSession == reopenable)
        #expect(entry.newestRunNotSkipped == latest)
    }
}

@Test func aJobWithoutARunWithASessionHasNoConversation() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("daily-report", name: "Daily report")
        try home.run(id, at: 10, .failed(exitCode: 1, message: "crashed"))
        #expect(home.state().entries.first?.newestRunWithSession == nil)
    }
}

@Test func aCommandJobsFailedRunShowsWhatWentWrongAndItsFolderAndNoConversation() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try JobID("cost-report")
        var settings = JobSettings(name: "Cost report", schedule: .daily(at: try TimeOfDay(parsing: "10:00")), cwd: folder.path)
        settings.agent = .command
        _ = try home.store.addJob(id, settings: settings, prompt: "./report.sh", now: addedAt, calendar: utcCalendar)
        let failed = try home.run(id, at: 10, .failed(exitCode: 3, message: "Reading the costs. / aws: the SSO session has expired"), agent: .command)

        let state = home.state()
        #expect(state.entries.first?.newestRunWithSession == nil)
        let row = try #require(makeSnapshot(state, now: now, calendar: utcCalendar).rows.first)
        #expect(row.mark == .failed)
        #expect(row.line.hasSuffix("Last run failed (exit code 3)"))
        let box = try #require(row.lastRun)
        #expect(box.isOpen)
        #expect(box.text.headline == "Failed with exit code 3")
        #expect(box.text.explanation == "Reading the costs. / aws: the SSO session has expired")
        #expect(box.text.run == failed)
        #expect(box.offersFolder && !box.offersConversation)
        #expect(row.actions == [.runNow, .pause, .edit, .showRunFolder, .hideWhatWentWrong, .delete])
    }
}

/// The icon's look and the row of the job's only entry, with launchd not asked, so that the scheduler leaves the look alone.
private func shown(_ home: Home) throws -> (look: IconLook, row: Row) {
    let snapshot = makeSnapshot(home.state(launchd: nil), now: now, calendar: utcCalendar)
    return (snapshot.look, try #require(snapshot.rows.first))
}

/// Status reads no skipped run, so a skipped run neither shows a failure nor clears one.
@Test func aSkippedRunNeitherShowsNorClearsAFailure() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("daily-report", name: "Daily report")
        let failed = try home.run(id, at: 10, .failed(exitCode: 1, message: "crashed"))
        try home.run(id, at: 20, .skipped(.overlap))
        try home.run(id, at: 30, .skipped(.stale))
        var (look, row) = try shown(home)
        #expect(look == .attention)
        #expect(row.mark == .failed)
        #expect(row.lastRun?.text.run == failed)
        #expect(row.lastRun?.isOpen == true)

        try home.run(id, at: 40, succeeded)
        try home.run(id, at: 50, .skipped(.overlap))
        (look, row) = try shown(home)
        #expect(look == .normal)
        #expect(row.mark == .idle)
        #expect(row.lastRun == nil)
    }
}

/// A pause moves `armedAt` past the failed run, so the run stops counting, as a block does, and the resume does not
/// bring it back. The next run that fails or times out shows again, and a run that succeeds clears it.
@Test func aPauseClearsAFailureAndTheNextFailureShowsAgainUntilARunSucceeds() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let id = try home.add("daily-report", name: "Daily report")
        let failed = try home.run(id, at: 10, .failed(exitCode: 1, message: "crashed"))
        _ = try home.store.pauseJob(id, now: now)
        var (look, row) = try shown(home)
        #expect(look == .normal)
        #expect(row.mark == .paused)
        #expect(row.lastRun?.text.run == failed)
        #expect(row.lastRun?.isOpen == false)
        #expect(row.actions.contains(.showWhatWentWrong))

        _ = try home.store.resumeJob(id, now: now)
        (look, row) = try shown(home)
        #expect(look == .normal)
        #expect(row.mark == .idle)
        #expect(row.lastRun?.isOpen == false)

        // Runs that start a day after the job was added, which is after the resume.
        let timedOut = try home.run(id, at: 24 * 60 + 40, .timedOut)
        (look, row) = try shown(home)
        #expect(look == .attention)
        #expect(row.mark == .failed)
        #expect(row.lastRun?.text.run == timedOut)
        #expect(row.lastRun?.isOpen == true)

        try home.run(id, at: 24 * 60 + 50, succeeded)
        (look, row) = try shown(home)
        #expect(look == .normal)
        #expect(row.mark == .idle)
        #expect(row.lastRun == nil)
    }
}

@Test func eachMenuStateFindsTheTerminalAppsAsTheyAreWhenItIsMade() throws {
    try withTemporaryFolder { folder in
        let home = Home(folder: folder)
        let mac = FakeMac(in: folder, handler: terminalID)
        try mac.install(.terminal)
        try mac.install(.iTerm)
        let terminals = mac.terminals(userHome: home.userHome)
        // Each reload of the app passes the state before.
        func state(after before: MenuState?) -> MenuState {
            home.store.menuState(userHome: home.userHome, now: now, calendar: utcCalendar, launchd: nil, terminals: terminals, before: before)
        }
        try terminals.choice.save(terminals.now().offered.last)
        let chosen = state(after: nil)
        #expect(chosen.terminals.opener.name == "iTerm2")
        try mac.install(.cmux)
        #expect(state(after: chosen).terminals.offered.map(\.name) == ["Terminal", "cmux", "iTerm2"])
        mac.delete(iTermID)
        let gone = state(after: chosen)
        #expect(gone.terminals.opener.name == "Terminal")
        #expect(gone.terminals.notice == "iTerm2 is not on this Mac or does not say that it runs scripts, so conversations open in Terminal.")
        #expect(makeSnapshot(gone, now: now, calendar: utcCalendar).terminals == gone.terminals)
        try terminals.choice.save(nil)
        #expect(state(after: gone).terminals.notice == nil)
    }
}

@Test func aHomeThatDoesNotExistHasNoJobsAndNoProblems() throws {
    try withTemporaryFolder { folder in
        let state = Home(folder: folder).state()
        #expect(state.entries.isEmpty)
        #expect(state.problems.isEmpty)
    }
}
