import Foundation
@testable import JugiCore
import JugiMenuCore
import Testing

private let newYork = calendar("America/New_York")
private let now = utc("2026-12-11T15:00:00Z")
private let home = URL(filePath: "/Users/someone/.jugi", directoryHint: .isDirectory)
private let userHome = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
private let firstRun = RunID("20261211T140000Z-s")!
private let secondRun = RunID("20261211T150000Z-s")!
private let loginNeeded = Block(reason: .authentication, on: "Claude", detail: "Claude Code asked to log in.")

private func job(_ id: String, _ name: String, _ status: JobStatus, newest: RunID) -> JobEntry {
    let settings = JobSettings(name: name, schedule: .hourly, cwd: "/tmp")
    let job = Job(id: try! JobID(id), enabled: true, armedAt: utc("2026-12-01T00:00:00Z"), settings: settings)
    return JobEntry(job: job, status: status, newestRunNotSkipped: newest, newestRunWithSession: newest)
}

private func blocked(by run: RunID, _ id: String = "release-notes", _ name: String = "Release notes") -> JobEntry {
    job(id, name, .needsAttention(runID: run, block: loginNeeded, endedAt: utc("2026-12-11T14:01:00Z")), newest: run)
}

/// A job whose newest run ended with `outcome`, as `run`.
private func idle(last outcome: Outcome, run: RunID = firstRun) -> JobEntry {
    let last = LastRun(runID: run, outcome: outcome, endedAt: utc("2026-12-11T14:01:00Z"))
    return job("release-notes", "Release notes", .idle(last: last, nextFire: utc("2026-12-11T16:00:00Z")), newest: run)
}

/// What `jugi scheduler status` finds when the files give `health` and launchd says `launchd`.
private func scheduler(_ health: SchedulerHealth, _ launchd: LaunchdState = .loaded(lastEnd: .exited(0))) -> SchedulerReport {
    let check = SchedulerCheck(
        label: "io.github.dc7303.jugi.tick", file: "/Users/someone/Library/LaunchAgents/io.github.dc7303.jugi.tick.plist",
        health: health, launchd: launchd, program: "/opt/jugi/bin/jugi", heartbeat: nil
    )
    return SchedulerReport(
        check: check, findings: check.findings(store: Store(home: home), userHome: userHome, now: now, calendar: newYork, command: "scheduler status")
    )
}

private let working = scheduler(.ok)
private let stopped = scheduler(.broken([.programMissing(path: "/opt/jugi/bin/jugi")]))
private let off = scheduler(.off, .notLoaded)

private func snapshot(_ entries: [JobEntry] = [], scheduler: SchedulerReport? = working) -> Snapshot {
    makeSnapshot(MenuState(entries: entries, problems: [], scheduler: scheduler, terminals: terminalOnly), now: now, calendar: newYork)
}

private let firstAlert = Alert(id: "release-notes/20261211T140000Z-s", title: "Release notes", body: "Claude: login needed")
private let secondAlert = Alert(id: "release-notes/20261211T150000Z-s", title: "Release notes", body: "Claude: login needed")
private let stoppedAlert = Alert(
    id: "automatic-runs", title: "Automatic runs are not working", body: "The jugi program that automatic runs start is missing: /opt/jugi/bin/jugi"
)

/// Feeds snapshots to a teller, as the app does at each reload, with the seconds of the Mac being awake since `start`.
private struct Reloads {
    var teller: Teller
    let start = SuspendingClock.now

    init(_ folder: URL, home: URL = home) {
        teller = Teller(files: MenuFiles(userHome: folder), home: home)
    }

    mutating func alerts(_ snapshot: Snapshot, at seconds: Int = 0, known: Bool = true, switchOn: Bool = true) -> [Alert] {
        teller.news(in: snapshot, schedulerKnown: known, awake: start + .seconds(seconds), switchOn: switchOn).alerts
    }
}

@Test func aNewBlockTellsTheJobsNameAndTheBlocksHeadlineOnce() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)])) == [firstAlert])
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)]), at: 30) == [])
    }
}

@Test func anAppThatStartsAgainDoesNotTellTheSameRunAgain() throws {
    try withTemporaryFolder { folder in
        var before = Reloads(folder)
        #expect(before.alerts(snapshot([blocked(by: firstRun)])) == [firstAlert])
        var after = Reloads(folder)
        #expect(after.alerts(snapshot([blocked(by: firstRun)])) == [])
        #expect(after.alerts(snapshot([blocked(by: secondRun)])) == [secondAlert])
    }
}

@Test func anotherBlockedRunOfTheSameJobTellsAgain() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)])) == [firstAlert])
        #expect(reloads.alerts(snapshot([blocked(by: secondRun)])) == [secondAlert])
    }
}

@Test func aBlockThatClearedAndANewBlockTellsAgain() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)])) == [firstAlert])
        #expect(reloads.alerts(snapshot([idle(last: .blocked(loginNeeded))])) == [])
        #expect(reloads.alerts(snapshot([blocked(by: secondRun)])) == [secondAlert])
    }
}

@Test func eachJobThatNeedsAttentionTellsOnce() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        let other = Alert(id: "daily/20261211T150000Z-s", title: "Daily report", body: "Claude: login needed")
        #expect(reloads.alerts(snapshot([blocked(by: firstRun), blocked(by: secondRun, "daily", "Daily report")])) == [other, firstAlert])
        #expect(reloads.alerts(snapshot([blocked(by: firstRun), blocked(by: secondRun, "daily", "Daily report")])) == [])
    }
}

private let exitCode1 = Outcome.failed(exitCode: 1, message: "exit code 1")

/// What the teller posts for a run of `idle` that failed or timed out: the job's name and the headline of the row's box.
private func failureAlert(_ run: RunID, _ headline: String) -> Alert {
    Alert(id: "release-notes/\(run.rawValue)", title: "Release notes", body: headline)
}

@Test(arguments: zip([exitCode1, .failed(exitCode: nil, message: "killed"), .timedOut], ["Failed with exit code 1", "Failed", "Timed out"]))
func aRunThatFailedOrTimedOutTellsTheJobsNameAndTheHeadlineOfItsBoxOnce(_ outcome: Outcome, _ headline: String) throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot([idle(last: .succeeded(summary: "Wrote the digest."))])) == [])
        #expect(reloads.alerts(snapshot([idle(last: outcome, run: secondRun)])) == [failureAlert(secondRun, headline)])
        #expect(reloads.alerts(snapshot([idle(last: outcome, run: secondRun)]), at: 30) == [])
        var after = Reloads(folder)
        #expect(after.alerts(snapshot([idle(last: outcome, run: secondRun)])) == [])
    }
}

@Test func eachRunThatFailsTellsAgainAndABlockedRunStillTellsOnce() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot([idle(last: exitCode1)])) == [failureAlert(firstRun, "Failed with exit code 1")])
        #expect(reloads.alerts(snapshot([idle(last: .timedOut, run: secondRun)])) == [failureAlert(secondRun, "Timed out")])
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)])) == [firstAlert])
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)])) == [])
    }
}

/// Something outside the job ended a run that was stopped or that ended without a result, and the person acted on a job
/// that they paused, or paused and resumed, after its run failed.
@Test(arguments: [idle(last: Runner.interrupted), idle(last: .interrupted), paused(idle(last: exitCode1)), resumed(idle(last: .timedOut))])
func aRunWithoutARedMarkTellsNothing(_ entry: JobEntry) throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot([entry])) == [])
    }
}

/// The job of `entry`, paused since its last run ended.
private func paused(_ entry: JobEntry) -> JobEntry {
    guard case .idle(let last, _) = entry.status else { return entry }
    var entry = entry
    entry.job.enabled = false
    entry.status = .paused(last: last)
    return entry
}

/// The job of `entry` after a pause and a resume at 14:30, which move `armedAt` past its last run.
private func resumed(_ entry: JobEntry) -> JobEntry {
    var entry = entry
    entry.job.armedAt = utc("2026-12-11T14:30:00Z")
    return entry
}

@Test func withTheSwitchOffAFailedRunIsNotedAndNeverToldLater() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot([idle(last: exitCode1)]), switchOn: false) == [])
        #expect(reloads.alerts(snapshot([idle(last: exitCode1)])) == [])
        var after = Reloads(folder)
        #expect(after.alerts(snapshot([idle(last: exitCode1)])) == [])
        #expect(after.alerts(snapshot([idle(last: .timedOut, run: secondRun)])) == [failureAlert(secondRun, "Timed out")])
    }
}

/// A file from before the app told about failed runs has no `failed`. The next write adds it.
@Test func aToldFileWrittenBeforeFailedRunsWereToldIsRead() throws {
    try withTemporaryFolder { folder in
        try write("""
            {
              "home": "/Users/someone/.jugi",
              "blocked": {"release-notes": "20261211T140000Z-s"},
              "stopped": false
            }

            """, to: folder.appending(path: "Library/Application Support/io.github.dc7303.jugi.menu/told.json"))
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)])) == [])
        #expect(reloads.alerts(snapshot([idle(last: .timedOut, run: secondRun)])) == [failureAlert(secondRun, "Timed out")])
        var after = Reloads(folder)
        #expect(after.alerts(snapshot([idle(last: .timedOut, run: secondRun)])) == [])
        #expect(after.alerts(snapshot([blocked(by: firstRun)])) == [])
    }
}

@Test func automaticRunsThatStopWorkingTellOnceUntilTheyWorkAgain() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 0) == [])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 119) == [])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 120) == [stoppedAlert])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 900) == [])
        #expect(reloads.alerts(snapshot(scheduler: working), at: 930) == [])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 960) == [])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 1080) == [stoppedAlert])
    }
}

@Test func automaticRunsThatWorkAgainWithinTwoMinutesTellNothing() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        // As after the Mac wakes: the heartbeat is old until the first check runs a few seconds later.
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 0) == [])
        #expect(reloads.alerts(snapshot(scheduler: working), at: 5) == [])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 100) == [])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 219) == [])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 220) == [stoppedAlert])
    }
}

@Test func anAppThatStartsAgainDoesNotTellAgainThatAutomaticRunsStoppedUntilTheyWork() throws {
    try withTemporaryFolder { folder in
        var before = Reloads(folder)
        _ = before.alerts(snapshot(scheduler: stopped), at: 0)
        #expect(before.alerts(snapshot(scheduler: stopped), at: 120) == [stoppedAlert])
        var after = Reloads(folder)
        #expect(after.alerts(snapshot(scheduler: stopped), at: 0) == [])
        #expect(after.alerts(snapshot(scheduler: stopped), at: 600) == [])
        #expect(after.alerts(snapshot(scheduler: working), at: 630) == [])
        var later = Reloads(folder)
        #expect(later.alerts(snapshot(scheduler: stopped), at: 0) == [])
        #expect(later.alerts(snapshot(scheduler: stopped), at: 120) == [stoppedAlert])
    }
}

@Test func automaticRunsThatAreOffDoNotCountAsWorking() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        _ = reloads.alerts(snapshot(scheduler: stopped), at: 0)
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 120) == [stoppedAlert])
        #expect(reloads.alerts(snapshot(scheduler: off), at: 200) == [])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 300) == [])
        #expect(reloads.alerts(snapshot(scheduler: stopped), at: 600) == [])
    }
}

@Test func beforeLaunchdAnswersTheSchedulerNeitherTellsNorCountsAsWorking() throws {
    try withTemporaryFolder { folder in
        var before = Reloads(folder)
        _ = before.alerts(snapshot(scheduler: stopped), at: 0)
        #expect(before.alerts(snapshot(scheduler: stopped), at: 120) == [stoppedAlert])
        // A new app shows no notice until launchd answers, and that says nothing about automatic runs.
        var after = Reloads(folder)
        #expect(after.alerts(snapshot(scheduler: nil), at: 0, known: false) == [])
        #expect(after.alerts(snapshot(scheduler: stopped), at: 10) == [])
        #expect(after.alerts(snapshot(scheduler: stopped), at: 600) == [])
    }
}

@Test func withTheSwitchOffNothingIsPostedAndTurningItOnDoesNotTellWhatHappenedMeanwhile() throws {
    try withTemporaryFolder { folder in
        var reloads = Reloads(folder)
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)], scheduler: stopped), at: 0, switchOn: false) == [])
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)], scheduler: stopped), at: 120, switchOn: false) == [])
        #expect(reloads.alerts(snapshot([blocked(by: firstRun)], scheduler: stopped), at: 150) == [])
        #expect(reloads.alerts(snapshot([blocked(by: secondRun)], scheduler: stopped), at: 180) == [secondAlert])
    }
}

@Test func aRecordAboutAnotherJugiHomeCountsForNothing() throws {
    try withTemporaryFolder { folder in
        var first = Reloads(folder)
        #expect(first.alerts(snapshot([blocked(by: firstRun)])) == [firstAlert])
        var other = Reloads(folder, home: URL(filePath: "/Users/someone/other-home", directoryHint: .isDirectory))
        #expect(other.alerts(snapshot([blocked(by: firstRun)])) == [firstAlert])
    }
}

@Test func whenTheAppCannotKeepWhatItToldItSaysWhereOnceAndTellsNothingTwiceWhileItRuns() throws {
    try withTemporaryFolder { folder in
        // A file where the app's folder belongs, so that the folder cannot be made.
        let appFolder = folder.appending(path: "Library/Application Support/io.github.dc7303.jugi.menu")
        try write("", to: appFolder)
        var teller = Teller(files: MenuFiles(userHome: folder), home: home)
        let news = teller.news(in: snapshot([blocked(by: firstRun)]), schedulerKnown: true, awake: .now, switchOn: true)
        #expect(news.alerts == [firstAlert])
        #expect(news.problem?.contains(appFolder.path) == true)
        let again = teller.news(in: snapshot([blocked(by: secondRun)]), schedulerKnown: true, awake: .now, switchOn: true)
        #expect(again == News(alerts: [secondAlert]))
        #expect(teller.news(in: snapshot([blocked(by: secondRun)]), schedulerKnown: true, awake: .now, switchOn: true) == News(alerts: []))
        // Once the folder can be made, the app keeps what it told, and says it again when keeping fails again.
        try FileManager.default.removeItem(at: appFolder)
        _ = teller.news(in: snapshot([blocked(by: secondRun)]), schedulerKnown: true, awake: .now, switchOn: true)
        var restarted = Reloads(folder)
        #expect(restarted.alerts(snapshot([blocked(by: secondRun)])) == [])
        try FileManager.default.removeItem(at: appFolder)
        try write("", to: appFolder)
        let failedAgain = teller.news(in: snapshot([blocked(by: firstRun)]), schedulerKnown: true, awake: .now, switchOn: true)
        #expect(failedAgain.problem != nil)
    }
}

@Test func notificationsAreOnUntilThePersonTurnsThemOffAndTheChoiceLastsAcrossLaunches() throws {
    try withTemporaryFolder { folder in
        #expect(MenuFiles(userHome: folder).notificationsAreOn())
        try MenuFiles(userHome: folder).turnNotifications(false)
        #expect(!MenuFiles(userHome: folder).notificationsAreOn())
        try MenuFiles(userHome: folder).turnNotifications(true)
        #expect(MenuFiles(userHome: folder).notificationsAreOn())
    }
}

@Test func whenTheSwitchCannotBeKeptTheBannerSaysWhy() throws {
    try withTemporaryFolder { folder in
        try write("", to: folder.appending(path: "Library/Application Support/io.github.dc7303.jugi.menu"))
        #expect(throws: StartError.self) { try MenuFiles(userHome: folder).turnNotifications(false) }
        #expect(MenuFiles(userHome: folder).notificationsAreOn())
    }
}

/// A notification center that records what it would post, and what macOS answers once the person was asked.
private actor RecordingCenter: Notifier {
    private(set) var posted: [Alert] = []
    private(set) var asks = 0
    private var answered: NotificationPermission
    private let answer: Bool
    private let failure: (any Error)?

    init(_ permission: NotificationPermission = .notAsked, answer: Bool = true, failure: (any Error)? = nil) {
        answered = permission
        self.answer = answer
        self.failure = failure
    }

    func permission() -> NotificationPermission { answered }

    func ask() -> Bool {
        asks += 1
        answered = answer ? .allowed : .refused
        return answer
    }

    func post(_ alert: Alert) throws {
        if let failure { throw failure }
        posted.append(alert)
    }
}

@Test func macOSAsksThePersonTheFirstTimeTheAppHasSomethingToTellAndNotAgain() async {
    let center = RecordingCenter()
    #expect(await center.deliver([]) == nil)
    #expect(await center.asks == 0)
    #expect(await center.deliver([firstAlert]) == nil)
    #expect(await center.deliver([secondAlert, stoppedAlert]) == nil)
    #expect(await center.asks == 1)
    #expect(await center.posted == [firstAlert, secondAlert, stoppedAlert])
}

@Test func whenMacOSDoesNotAllowNotificationsNothingIsPosted() async {
    let refused = RecordingCenter(.refused)
    #expect(await refused.deliver([firstAlert]) == nil)
    #expect(await refused.asks == 0)
    #expect(await refused.posted == [])
    let declined = RecordingCenter(answer: false)
    #expect(await declined.deliver([firstAlert]) == nil)
    #expect(await declined.deliver([secondAlert]) == nil)
    #expect(await declined.asks == 1)
    #expect(await declined.posted == [])
}

@Test func whenMacOSCannotPostTheBannerSaysWhy() async {
    let failure = NSError(domain: "UNErrorDomain", code: 1, userInfo: [NSLocalizedDescriptionKey: "Notifications are not allowed for this application"])
    let center = RecordingCenter(.allowed, failure: failure)
    #expect(await center.deliver([firstAlert])?.contains("Notifications are not allowed for this application") == true)
}
