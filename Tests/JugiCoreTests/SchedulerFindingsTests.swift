import Foundation
@testable import JugiCore
import Testing

private let store = Store(home: URL(fileURLWithPath: "/srv/jugi-test", isDirectory: true))
private let userHome = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
private let now = utc("2026-12-08T10:00:30Z")

private func findings(launchd: LaunchdState, health: SchedulerHealth = .ok, home: Store = store) -> [Finding] {
    SchedulerCheck(
        label: "io.github.dc7303.jugi.tick.c736b643", file: "/Users/someone/Library/LaunchAgents/io.github.dc7303.jugi.tick.c736b643.plist",
        health: health, launchd: launchd, program: "/opt/example/bin/jugi", heartbeat: now
    ).findings(store: home, userHome: userHome, now: now, calendar: utcCalendar, command: "scheduler status")
}

/// A crash leaves a report that says why, and tick.log does not. A signal that something else sent, such as SIGTERM,
/// leaves no report.
@Test func aTickThatACrashEndedPointsToItsReportAndAnotherSignalToTheTickLog() {
    #expect(findings(launchd: .loaded(lastEnd: .signal(6, name: "Abort trap"))) == [Finding(
        problem: "Signal 6 (Abort trap) ended the last tick.", fix: "Read the newest jugi report in /Users/someone/Library/Logs/DiagnosticReports."
    )])
    #expect(findings(launchd: .loaded(lastEnd: .signal(15, name: "Terminated"))) == [Finding(
        problem: "Signal 15 (Terminated) ended the last tick.", fix: "Read /srv/jugi-test/scheduler/tick.log."
    )])
}

/// A tick that found the disk full exits with 2, and tick.log, on the same disk, then holds nothing. So the fix for the
/// exit code and for the heartbeat that grows old is to free space. Any other exit code points to tick.log.
@Test func aTickThatFoundTheDiskFullGetsTheFixThatFreesSpace() {
    let stale = SchedulerHealth.broken([.heartbeatStale(last: utc("2026-12-08T09:50:00Z"))])
    let freeSpace = "Free space on the disk that holds /srv/jugi-test/scheduler, which is full."
    #expect(findings(launchd: .loaded(lastEnd: .exited(2)), health: stale) == [
        Finding(problem: "No tick has run since Tue 2026-12-08 09:50.", fix: freeSpace),
        Finding(problem: "The last tick exited with 2, because the disk is full.", fix: freeSpace),
    ])
    let readLog = "Read /srv/jugi-test/scheduler/tick.log."
    #expect(findings(launchd: .loaded(lastEnd: .exited(1)), health: stale) == [
        Finding(problem: "No tick has run since Tue 2026-12-08 09:50.", fix: readLog),
        Finding(problem: "The last tick exited with 1.", fix: readLog),
    ])
}

/// The heartbeat's folder may lie on another disk than the home, where a link at scheduler/ leads, and the tick that
/// found the disk full could not write there.
@Test func aTickThatFoundTheDiskFullNamesTheDiskThatHoldsTheHeartbeat() throws {
    try withTemporaryFolder { folder in
        let home = folder.appending(component: "home")
        let elsewhere = folder.appending(path: "other-disk/heartbeat")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home.appending(component: "scheduler").path, withDestinationPath: elsewhere.path)
        #expect(findings(launchd: .loaded(lastEnd: .exited(2)), home: Store(home: home)) == [Finding(
            problem: "The last tick exited with 2, because the disk is full.",
            fix: "Free space on the disk that holds \(elsewhere.resolvingSymlinksInPath().path), which is full."
        )])
    }
}

/// chmod cannot make a folder on a disk mounted read-only writable, so there the fix gives only the system's words, as
/// jugi scheduler on does. Any other reason keeps the chmod fix.
@Test func aHeartbeatFolderOnADiskMountedReadOnlyGetsNoChmodFix() {
    let folder = "/Volumes/Archive/jugi/scheduler"
    func unwritable(_ problem: String) -> [Finding] {
        findings(launchd: .loaded(lastEnd: nil), health: .broken([.heartbeatUnwritable(folder: folder, problem: problem)]))
    }
    #expect(unwritable("Read-only file system") == [Finding(
        problem: "No tick can write the heartbeat in \(folder): Read-only file system.", fix: "Fix that problem with \(folder)."
    )])
    #expect(unwritable("Permission denied") == [Finding(
        problem: "No tick can write the heartbeat in \(folder): Permission denied.",
        fix: "Make \(folder) a folder that you can write to, such as with chmod u+rwx \(folder)."
    )])
}

@Test func statusSaysHowTheLastTickEnded() {
    #expect(LaunchdState.loaded(lastEnd: .exited(0)).text == "loaded, and the last tick exited with 0")
    #expect(LaunchdState.loaded(lastEnd: .exited(1)).text == "loaded, and the last tick exited with 1")
    #expect(LaunchdState.loaded(lastEnd: .exited(78)).text == "loaded, but launchd could not start the last tick (exit code 78)")
    #expect(LaunchdState.loaded(lastEnd: .signal(6, name: "Abort trap")).text == "loaded, and signal 6 (Abort trap) ended the last tick")
    #expect(LaunchdState.loaded(lastEnd: nil).text == "loaded, and no tick has ended since it was loaded")
    #expect(LaunchdState.notLoaded.text == "not loaded")
}

/// The menu bar app's Repair runs jugi scheduler on, so it offers that only for the problems whose fix it is.
@Test func onlyTheFixesThatRunJugiSchedulerOnAreTurningOn() {
    let turningOn: [(SchedulerHealth, LaunchdState)] = [
        (.off, .notLoaded),
        (.off, .loaded(lastEnd: nil)),
        (.broken([.entryUnreadable(path: "/x.plist", problem: "Label is missing or is not a string.")]), .loaded(lastEnd: .exited(0))),
        (.broken([.programMissing(path: "/opt/example/bin/jugi")]), .loaded(lastEnd: .exited(0))),
        (.broken([.notLoaded]), .notLoaded),
        (.ok, .loaded(lastEnd: .exited(EX_CONFIG))),
    ]
    for (health, launchd) in turningOn {
        #expect(findings(launchd: launchd, health: health).map(\.fixIsTurningOn) == [true], "\(health), \(launchd)")
    }
    let others: [(SchedulerHealth, LaunchdState)] = [
        (.broken([.heartbeatStale(last: nil)]), .loaded(lastEnd: .exited(0))),
        (.broken([.heartbeatStale(last: now.addingTimeInterval(600))]), .loaded(lastEnd: .exited(0))),
        (.broken([.heartbeatUnwritable(folder: "/srv/jugi-test/scheduler", problem: "Permission denied")]), .loaded(lastEnd: .exited(0))),
        (.broken([.jobsUnreadable(folder: "/srv/jugi-test/jobs", problem: "Permission denied")]), .loaded(lastEnd: .exited(0))),
        (.ok, .loaded(lastEnd: .exited(1))),
        (.ok, .loaded(lastEnd: .exited(Tick.diskFullExitCode))),
        (.ok, .loaded(lastEnd: .signal(SIGTERM, name: "Terminated"))),
        (.ok, .unknown("launchctl did not answer.")),
    ]
    for (health, launchd) in others {
        #expect(findings(launchd: launchd, health: health).map(\.fixIsTurningOn) == [false], "\(health), \(launchd)")
    }
}
