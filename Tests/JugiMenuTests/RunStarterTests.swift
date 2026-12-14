import Foundation
@testable import JugiCore
import JugiMenuCore
import os
import Testing

private struct FakeJugi {
    let folder: URL
    var program: URL { folder.appending(path: "bin/jugi") }
    var seen: URL { folder.appending(component: "seen", directoryHint: .isDirectory) }
    var home: URL { folder.appending(component: "a home's folder", directoryHint: .isDirectory) }

    init(in folder: URL, then body: String) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: seen, withIntermediateDirectories: true)
        try executable(shell: """
            [ "$1" = warm ] && exit 0
            printf '%s\\n' "$@" > '\(seen.path)/arguments'
            printf '%s' "$JUGI_HOME" > '\(seen.path)/home'
            \(body)
            """, at: program)
    }

    var starter: RunStarter {
        RunStarter(jugi: program, environment: ["JUGI_HOME": home.path, "PATH": "/usr/bin:/bin"])
    }

    func seen(_ name: String) throws -> String {
        try String(contentsOf: seen.appending(component: name), encoding: .utf8)
    }

    /// macOS checks a new executable the first time it starts, which takes seconds on a loaded Mac.
    func warmUp() throws {
        let warm = try Process.run(program, arguments: ["warm"])
        warm.waitUntilExit()
    }
}

/// An orphan that ended stays a zombie until launchd reaps it.
private func expectGone(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
    let pids = text.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
    #expect(!pids.isEmpty, sourceLocation: sourceLocation)
    let deadline = SuspendingClock.now + .seconds(2)
    for pid in pids {
        while kill(pid, 0) == 0, SuspendingClock.now < deadline { usleep(20_000) }
        #expect(kill(pid, 0) == -1 && errno == ESRCH, "the process \(pid) is still running", sourceLocation: sourceLocation)
    }
}

private final class Exit: Sendable {
    private let ending = OSAllocatedUnfairLock<Result<JugiCore.ExitStatus, StartError>?>(initialState: nil)
    private let reported = DispatchSemaphore(value: 0)

    func report(_ ending: Result<JugiCore.ExitStatus, StartError>) {
        self.ending.withLock { $0 = ending }
        reported.signal()
    }

    func wait() -> Result<JugiCore.ExitStatus, StartError>? {
        guard reported.wait(timeout: .now() + 30) == .success else { return nil }
        return ending.withLock { $0 }
    }
}

@Test func aRunStartsJugiRunForTheJobInASessionOfItsOwnWithTheEnvironmentItWasGiven() throws {
    try withTemporaryFolder { folder in
        let go = folder.appending(component: "go")
        let fake = try FakeJugi(in: folder, then: "while [ ! -e '\(go.path)' ]; do sleep 0.05; done; exit 2")
        let exit = Exit()
        let pid = try fake.starter.run(try JobID("daily-report")) { exit.report($0) }

        #expect(getsid(pid) == pid)
        #expect(getpgid(pid) == pid)
        try write("", to: go)
        #expect(exit.wait() == .success(.code(2)))
        #expect(try fake.seen("arguments") == "run\ndaily-report\n")
        #expect(try fake.seen("home") == fake.home.path)
    }
}

@Test func aRunThatEndsAtOnceStillReportsItsExitStatus() throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder, then: "exit 3")
        let exit = Exit()
        try fake.starter.run(try JobID("daily-report")) { exit.report($0) }
        #expect(exit.wait() == .success(.code(3)))
    }
}

@Test func aJugiThatIsMissingSaysWhereItWasLookedFor() throws {
    try withTemporaryFolder { folder in
        let missing = folder.appending(path: "bin/jugi")
        let error = #expect(throws: StartError.self) {
            try RunStarter(jugi: missing).run(try JobID("daily-report")) { _ in }
        }
        #expect(error?.description.contains(missing.path) == true)
    }
}

@Test func turningAutomaticRunsOnOrOffWaitsForJugiAndKeepsWhatItSaidOnFailure() throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder, then: """
            if [ "$2" = on ]; then
                echo 'Error: launchctl refused the entry.' >&2
                exit 1
            fi
            """)
        let error = #expect(throws: StartError.self) { try fake.starter.scheduler(.on) }
        #expect(error?.description == "launchctl refused the entry.")
        #expect(try fake.seen("arguments") == "scheduler\non\n")
        try fake.starter.scheduler(.off)
        #expect(try fake.seen("arguments") == "scheduler\noff\n")
    }
}

@Test func aFailureWithNothingOnStandardErrorSaysTheLastLineOfStandardOutput() throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder, then: "printf 'Checking the entry.\\nThe entry names a jugi that is gone.\\n\\n'; exit 1")
        let error = #expect(throws: StartError.self) { try fake.starter.scheduler(.on) }
        #expect(error?.description == "The entry names a jugi that is gone.")
    }
}

@Test func aFailureAfterWaitingForAnotherOnOrOffSaysTheErrorAlone() throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder, then: """
            echo 'Waiting up to 40 seconds for another jugi scheduler on or off of this home to end.' >&2
            echo 'Error: Another jugi scheduler on or off for this home held its lock for 40 seconds.' >&2
            exit 1
            """)
        let error = #expect(throws: StartError.self) { try fake.starter.scheduler(.on) }
        #expect(error?.description == "Another jugi scheduler on or off for this home held its lock for 40 seconds.")
    }
}

@Test func aSchedulerCommandStillRunningAtTheLimitIsStoppedWithEveryProcessInItsGroup() throws {
    try withTemporaryFolder { folder in
        // It ignores SIGTERM, and so does its child.
        let fake = try FakeJugi(in: folder, then: """
            trap '' TERM
            /bin/sleep 60 &
            echo "$$ $!" > '\(folder.path)/seen/pids'
            while :; do /bin/sleep 1; done
            """)
        try fake.warmUp()
        let start = SuspendingClock.now
        let error = #expect(throws: StartError.self) { try fake.starter.scheduler(.off, limit: .seconds(3)) }
        #expect(SuspendingClock.now - start < .seconds(10))
        #expect(error?.description == "Turning off automatic runs did not finish within 3 seconds, so jugi stopped it. Try again in a minute. If it does not finish again, restart the Mac, then try again.")
        expectGone(try fake.seen("pids"))
        #expect(try fake.seen("pids").split(whereSeparator: \.isWhitespace).count == 2)
    }
}

@Test func aSchedulerCommandThatSIGTERMEndsAtTheLimitTakesAlongAChildThatIgnoresIt() throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder, then: """
            (trap '' TERM; exec /bin/sleep 60) &
            echo $! > '\(folder.path)/seen/pids'
            while :; do /bin/sleep 1; done
            """)
        try fake.warmUp()
        let error = #expect(throws: StartError.self) { try fake.starter.scheduler(.on, limit: .seconds(3)) }
        #expect(error?.description.hasPrefix("Turning on automatic runs did not finish within 3 seconds") == true)
        expectGone(try fake.seen("pids"))
    }
}

@Test(arguments: [0, 1])
func aSchedulerCommandThatEndsLeavesNothingRunningInItsGroup(exitCode: Int) throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder, then: """
            (trap '' TERM; exec /bin/sleep 60) &
            echo $! > '\(folder.path)/seen/pids'
            echo 'Error: launchctl refused the entry.' >&2
            exit \(exitCode)
            """)
        try fake.warmUp()
        if exitCode == 0 {
            try fake.starter.scheduler(.on)
        } else {
            let error = #expect(throws: StartError.self) { try fake.starter.scheduler(.on) }
            #expect(error?.description == "launchctl refused the entry.")
        }
        expectGone(try fake.seen("pids"))
    }
}

@Test func stoppingTheSchedulerCommandsStopsTheGroupAndEndsTheWait() throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder, then: """
            trap '' TERM
            /bin/sleep 60 &
            echo "$$ $!" > '\(folder.path)/seen/pids.new'
            mv '\(folder.path)/seen/pids.new' '\(folder.path)/seen/pids'
            while :; do /bin/sleep 1; done
            """)
        try fake.warmUp()
        let starter = fake.starter
        let ending = OSAllocatedUnfairLock<StartError?>(initialState: nil)
        let ended = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            do throws(StartError) {
                try starter.scheduler(.on)
            } catch {
                ending.withLock { $0 = error }
            }
            ended.signal()
        }
        let pids = fake.seen.appending(component: "pids")
        let deadline = SuspendingClock.now + .seconds(20)
        while !FileManager.default.fileExists(atPath: pids.path), SuspendingClock.now < deadline { usleep(20_000) }

        starter.stopSchedulerCommands()
        #expect(ended.wait(timeout: .now() + 5) == .success)
        #expect(ending.withLock { $0 } == StartError("Turning on automatic runs was stopped because jugi quit."))
        expectGone(try fake.seen("pids"))
    }
}

@Test func whileTheCommandRunsTheAppSaysWhatItIsDoingAndHowLongItWaits() {
    #expect(RunStarter.schedulerLimit == .seconds(80))
    #expect(RunStarter.SchedulerChange.on.progress == "Turning on automatic runs. This can take up to 80 seconds: jugi first waits for any change to automatic runs that is already under way, then for macOS to load the launch file and for the first check that starts jobs on time.")
    #expect(RunStarter.SchedulerChange.off.progress == "Turning off automatic runs. This can take up to 80 seconds: jugi first waits for any change to automatic runs that is already under way, then for macOS to unload the launch file.")
}

@Test func theAppWaitsLongerThanTheLongestJugiSchedulerOn() {
    let control = SchedulerControl(
        store: Store(home: URL(filePath: "/nonexistent")), userHome: URL(filePath: "/nonexistent"), launchctl: SystemLaunchctl(),
        clock: Date.init, sleep: { _ in }
    )
    // The lock, then two launchctl calls that may each run out of time, then the first tick.
    let longestOn = Duration.seconds(control.lockWait) + (SystemLaunchctl().limit + SystemLaunchctl.stopGrace) * 2 + .seconds(control.tickWait)
    #expect(longestOn == .seconds(72))
    #expect(RunStarter.schedulerLimit >= longestOn + .seconds(5))
}

@Test func aBannerAboutAnActionGoesAwayWhenTheSameActionSucceeds() throws {
    let report = try JobID("daily-report"), check = try JobID("gh-check")
    let turnOn = Banner("launchctl refused the entry.", about: .scheduler(.on))
    #expect(turnOn.after(.scheduler(.on)) == nil)
    #expect(turnOn.after(.scheduler(.off)) == turnOn)
    let run = Banner("Daily report did not start.", about: .run(report))
    #expect(run.after(.run(report)) == nil)
    #expect(run.after(.run(check)) == run)
    #expect(run.after(.resume(report)) == run)
    let watching = Banner("jugi cannot watch its folder.")
    #expect(watching.after(.scheduler(.on)) == watching)
}

@Test func aFailureThatPrintsNothingSaysHowJugiEnded() throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder, then: "exit 64")
        let error = #expect(throws: StartError.self) { try fake.starter.scheduler(.on) }
        #expect(error?.description == "jugi scheduler on ended with exit code 64.")
    }
}

@Test func theConversationScriptDeletesItselfAndOpensTheRunWithJugiInItsHome() throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder, then: "exit 0")
        let home = folder.appending(component: "it's a home", directoryHint: .isDirectory)
        let script = try fake.starter.conversationScript(
            home: home, job: try JobID("daily-report"), run: RunID("20261209T090000Z-s")!, in: folder
        )
        #expect(script.pathExtension == "command")
        let mode = try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)

        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = [script.path]
        shell.environment = ["PATH": "/usr/bin:/bin"]
        try shell.run()
        shell.waitUntilExit()
        #expect(shell.terminationStatus == 0)
        #expect(try fake.seen("arguments") == "open\ndaily-report\n20261209T090000Z-s\n")
        #expect(try fake.seen("home") == home.path)
        #expect(!FileManager.default.fileExists(atPath: script.path))
    }
}

@Test func theCopiedCommandNamesTheJugiBesideTheAppAndAHomeOtherThanTheDefault() throws {
    let starter = RunStarter(jugi: URL(filePath: "/Applications/Jugi.app/Contents/MacOS/jugi"))
    let userHome = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
    let job = try JobID("daily-report"), run = RunID("20261209T090000Z-s")!
    #expect(starter.conversationCommand(home: userHome.appending(component: ".jugi", directoryHint: .isDirectory), userHome: userHome, job: job, run: run)
        == "/Applications/Jugi.app/Contents/MacOS/jugi open daily-report 20261209T090000Z-s")
    #expect(starter.conversationCommand(home: URL(filePath: "/Users/someone/.jugi-test"), userHome: userHome, job: job, run: run)
        == "JUGI_HOME=/Users/someone/.jugi-test /Applications/Jugi.app/Contents/MacOS/jugi open daily-report 20261209T090000Z-s")
}

@Test(arguments: ["/bin/sh", "/bin/zsh"], [false, true])
func theCopiedCommandOpensTheRunInTheAppsHomeFromAShellWithoutJugiOnItsPath(shell: String, defaultHome: Bool) throws {
    try withTemporaryFolder { folder in
        let fake = try FakeJugi(in: folder.appending(component: "Jugi app"), then: "exit 0")
        let userHome = folder.appending(component: "a user's home", directoryHint: .isDirectory)
        let home = defaultHome ? userHome.appending(component: ".jugi", directoryHint: .isDirectory) : fake.home
        let command = fake.starter.conversationCommand(home: home, userHome: userHome, job: try JobID("daily-report"), run: RunID("20261209T090000Z-s")!)

        let pasted = Process()
        pasted.executableURL = URL(filePath: shell)
        pasted.arguments = shell.hasSuffix("zsh") ? ["-f", "-c", command] : ["-c", command]
        pasted.environment = ["PATH": "/usr/bin:/bin", "HOME": userHome.path]
        try pasted.run()
        pasted.waitUntilExit()
        #expect(pasted.terminationStatus == 0)
        #expect(try fake.seen("arguments") == "open\ndaily-report\n20261209T090000Z-s\n")
        // Without JUGI_HOME, jugi reads the default home.
        #expect(try fake.seen("home") == (defaultHome ? "" : home.path))
    }
}

private struct NoTerminal: LocalizedError {
    var errorDescription: String? { "No application knows how to open the script." }
}

/// What `RunStarter.openConversation` handed to the opener: the script, and the app to open it with.
private final class Opened: Sendable {
    private let opened = OSAllocatedUnfairLock<(script: URL, app: URL)?>(initialState: nil)

    func record(_ script: URL, _ app: URL) { opened.withLock { $0 = (script, app) } }
    var url: URL? { opened.withLock { $0?.script } }
    var app: URL? { opened.withLock { $0?.app } }
}

@Test func aConversationOpensInTheAppThatOpensConversationsWhenThePersonAsks() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(component: "jugi-menu-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let mac = FakeMac(in: folder, handler: terminalID)
    let terminal = try mac.install(.terminal)
    let iTerm = try mac.install(.iTerm)
    let terminals = mac.terminals(userHome: folder)
    try terminals.choice.save(terminals.now().offered.first { $0.id == iTermID })
    let starter = RunStarter(jugi: folder.appending(path: "bin/jugi"))
    let opened = Opened()
    let open = {
        try await starter.openConversation(
            home: folder, job: try JobID("daily-report"), run: RunID("20261209T090000Z-s")!, in: folder, terminals: terminals
        ) { opened.record($0, $1) }
    }
    try await open()
    #expect(opened.app == iTerm)
    mac.delete(iTermID)
    try await open()
    #expect(opened.app == terminal)
}

@Test(arguments: [false, true])
func aConversationScriptThatCannotBeOpenedIsRemovedAndTheAppSaysWhy(opens: Bool) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(component: "jugi-menu-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let mac = FakeMac(in: folder, handler: terminalID)
    try mac.install(.terminal)
    try mac.install(.iTerm)
    let terminals = mac.terminals(userHome: folder)
    try terminals.choice.save(terminals.now().offered.first { $0.id == iTermID })
    let starter = RunStarter(jugi: folder.appending(path: "bin/jugi"))
    let opened = Opened()
    let open = {
        try await starter.openConversation(
            home: folder, job: try JobID("daily-report"), run: RunID("20261209T090000Z-s")!, in: folder, terminals: terminals
        ) {
            opened.record($0, $1)
            if !opens { throw NoTerminal() }
        }
    }
    if opens {
        try await open()
    } else {
        let error = await #expect(throws: StartError.self) { try await open() }
        #expect(error?.description == "jugi could not open the conversation in iTerm2: No application knows how to open the script.")
    }
    let script = try #require(opened.url)
    // A script that opened removes itself when it runs.
    #expect(FileManager.default.fileExists(atPath: script.path) == opens)
}

@Test(arguments: [
    (.success(.code(0)), nil),
    (.success(.code(1)), nil),
    (.success(.code(2)), nil),
    (.success(.code(3)), "Daily report did not start. It was already running, or it was just deleted."),
    (.success(.code(64)), "Daily report did not run: jugi run daily-report ended with exit code 64."),
    (.success(.signal(9)), "Daily report did not run: jugi run daily-report was stopped by signal 9."),
    (.failure(StartError("No child processes")), "jugi could not learn how the run of Daily report ended: No child processes."),
] as [(Result<JugiCore.ExitStatus, StartError>, String?)])
func theAppSaysSomethingOnlyWhenARunItStartedLeftNoRecordOfItsOwn(
    ending: Result<JugiCore.ExitStatus, StartError>, notice: String?
) throws {
    #expect(RunStarter.notice(name: "Daily report", id: try JobID("daily-report"), ending: ending) == notice)
}
