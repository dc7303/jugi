import Foundation
@testable import JugiCore
import Testing

/// The peak memory of this process so far, in bytes.
private func peakMemory() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return usage.ru_maxrss
}

/// Starts a fake program once and waits for it. The malware scanner checks a new script when it first starts, which
/// can take seconds while the suite runs, so a test that times a step starts the step's script once beforehand.
private func startOnce(_ program: URL, _ arguments: String...) throws {
    let process = Process()
    process.executableURL = program
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
}

/// When the interactive shell fails, jugi reads the environment from a login shell that skips the interactive
/// startup files. An agent missing from that PATH may be on the interactive one, so the message says what failed.
@Test(arguments: [
    ("exit 3", 30, "exited with code 3 without printing its environment"),
    ("exec /bin/sleep 60", 10, "did not finish within 10 seconds"),
])
func anAgentMissingAfterTheInteractiveShellFailedSaysWhatFailed(interactive: String, limit: Int, problem: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, shell: """
            case " $* " in *" -i "*) \(interactive);; esac
            export PATH=/usr/bin:/bin
            """)
        // The plain login shell must finish within the limit that stops the interactive one.
        try startOnce(fixture.shell, "-c", "true")
        var limits = RunFixture.limits
        limits.shell = .seconds(limit)
        guard case .failed(nil, let message)? = try fixture.outcome(of: fixture.runner(limits: limits).run(fixture.id, trigger: .manual)) else {
            Issue.record("expected a failed run")
            return
        }
        let shell = fixture.shell.path
        #expect(message == "claude is not on the PATH of your login shell. \(shell) -l -i \(problem), so jugi read the environment of \(shell) -l, which skips the startup files that only an interactive shell reads. Check that \(shell) -l -i -c true finishes by itself in a terminal.")
        #expect(!fixture.agentStarted)
    }
}

/// A precheck can print without end, so jugi reads only the end of its log for the last line, and the run's memory
/// does not grow with the log. The log here is 32 MiB of short lines, the last line, and then 200 KB of blank lines.
/// It runs in a process of its own, so that no other test adds to its peak memory.
@Test func aPrecheckThatPrintedALotIsReadFromTheEndOfItsLog() async {
    await #expect(processExitsWith: .success) {
        try withTemporaryFolder { folder in
            let fixture = try RunFixture(in: folder) {
                $0.precheck = "/usr/bin/yes checking | /usr/bin/head -c 33554432; echo; echo ' gh: not logged in '; /usr/bin/yes '' | /usr/bin/head -c 200000; exit 1"
            }
            let before = peakMemory()
            let report = try fixture.runner().run(fixture.id, trigger: .manual)
            guard case .recorded(let run) = report, case .blocked(let block)? = run.outcome, block.detail == "gh: not logged in" else { exit(2) }
            guard peakMemory() - before < 16 << 20 else { exit(3) }
        }
    }
}

/// jugi reads at most the last 64 KiB of the precheck's log, and that window can start inside a character. The
/// block's detail keeps the whole characters after it. Here the window starts on the last byte of a three-byte one.
@Test func aPrecheckLineCutInsideACharacterKeepsOnlyWholeCharacters() throws {
    try withTemporaryFolder { folder in
        let line = folder.appending(component: "line")
        try write(String(repeating: "가", count: 30_000) + "\n", to: line)
        let fixture = try RunFixture(in: folder) { $0.precheck = "/bin/cat \(line.path); exit 1" }
        let report = try fixture.runner().run(fixture.id, trigger: .manual)
        guard case .blocked(let block)? = try fixture.outcome(of: report) else {
            Issue.record("expected a blocked run, got \(report)")
            return
        }
        #expect(block.detail == String(repeating: "가", count: 21_845))
    }
}

/// A run that times out after the agent's result keeps the cost and the session of that result.
@Test func aRunThatTimesOutKeepsTheCostAndSessionOfTheAgentsResult() throws {
    try withTemporaryFolder { folder in
        let done = Fake.result(text: "done", report: Fake.report("completed", summary: "Done."))
        let fixture = try RunFixture(in: folder, agent: "\(Fake.prints(Fake.initEvent, done))\nexec /bin/sleep 30")
        var limits = RunFixture.limits
        limits.agent = .seconds(5)
        let report = try fixture.runner(limits: limits).run(fixture.id, trigger: .manual)
        #expect(try fixture.outcome(of: report) == .timedOut)
        guard case .recorded(let run) = report else { return }
        #expect(run.costUSD == 0.25)
        #expect(run.sessionID == "session-1")
    }
}

/// SIGINT and SIGHUP stop a run as SIGTERM does. It runs in a process of its own, because the fake agent sends the
/// signal to its parent. The exit code names the signal that failed.
@Test func aRunThatGetsSIGINTOrSIGHUPStopsTheAgentAndRecordsThatItWasInterrupted() async {
    await #expect(processExitsWith: .success) {
        for (index, signal) in ["INT", "HUP"].enumerated() {
            try withTemporaryFolder { folder in
                let fixture = try RunFixture(in: folder, agent: "kill -\(signal) $PPID\n\(Fake.hangs)")
                var runner = try fixture.runner()
                runner.stopsOnSignals = true
                let start = ContinuousClock.now
                let report = try runner.run(fixture.id, trigger: .manual)
                guard ContinuousClock.now - start < Fake.stopBound else { exit(Int32(10 + index)) }
                guard case .recorded(let run) = report, run.outcome == Runner.interrupted,
                      try fixture.store.loadRun(run.id, of: fixture.id) == run else { exit(Int32(20 + index)) }
            }
        }
    }
}

/// A signal that arrives after the run started and before the agent did stops the run before its login shell
/// starts. It runs in a process of its own, because it signals itself.
@Test func aSignalBeforeTheAgentStartsStopsTheRunAndStartsNothing() async {
    await #expect(processExitsWith: .success) {
        try withTemporaryFolder { folder in
            let fixture = try RunFixture(in: folder, shell: ": > \(folder.path)/seen/shell")
            var runner = try fixture.runner()
            runner.stopsOnSignals = true
            let report = try runner.run(fixture.id, trigger: .manual) { _ in kill(getpid(), SIGTERM) }
            guard case .recorded(let run) = report, run.outcome == Runner.interrupted,
                  try fixture.store.loadRun(run.id, of: fixture.id) == run else { exit(2) }
            guard !FileManager.default.fileExists(atPath: fixture.seen.appending(component: "shell").path), !fixture.agentStarted else { exit(3) }
        }
    }
}

/// The precheck has a time limit of its own. Every other step gets more time than the bound here allows.
@Test func aPrecheckPastItsOwnTimeLimitBlocksTheRun() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder) { $0.precheck = "exec /bin/sleep 60" }
        var limits = RunFixture.limits
        limits.shell = .seconds(60)
        limits.loginCheck = .seconds(60)
        limits.agent = .seconds(60)
        limits.precheck = .seconds(2)
        try startOnce(fixture.shell, "-c", "true")
        try startOnce(fixture.bin.appending(component: "claude"), "auth", "status")
        let start = ContinuousClock.now
        let report = try fixture.runner(limits: limits).run(fixture.id, trigger: .manual)
        #expect(ContinuousClock.now - start < .seconds(45), "the run waited for the precheck to end by itself")
        #expect(try fixture.outcome(of: report) == .blocked(Block(reason: .precheck, on: "exec /bin/sleep 60", detail: "The precheck did not finish within 2 seconds.")))
        #expect(!fixture.agentStarted)
    }
}

/// Blank lines count as printing nothing.
@Test(arguments: [
    ("exit 3", "The precheck exited with code 3 and printed nothing."),
    ("echo; echo ' '; kill -KILL $$", "The precheck was stopped by a signal and printed nothing."),
])
func aPrecheckThatPrintsNothingSaysHowItEnded(precheck: String, detail: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder) { $0.precheck = precheck }
        let report = try fixture.runner().run(fixture.id, trigger: .manual)
        #expect(try fixture.outcome(of: report) == .blocked(Block(reason: .precheck, on: precheck, detail: detail)))
        #expect(!fixture.agentStarted)
    }
}

/// The login check's output names the account, so none of it may reach a file, from standard output or error.
@Test func nothingTheLoginCheckPrintsReachesAFile() throws {
    try withTemporaryFolder { folder in
        let account = "someone-\(UUID().uuidString)@example.com"
        let fixture = try RunFixture(in: folder, login: """
            echo '{"loggedIn": true, "email": "\(account)"}'; echo 'Logged in as \(account)' >&2; exit 0
            """)
        #expect(try fixture.outcome(of: fixture.runner().run(fixture.id, trigger: .manual)) == .succeeded(summary: "Summarized 3 pull requests."))
        for root in [fixture.home, fixture.work] {
            for case let file as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) ?? .init() {
                guard let data = try? Data(contentsOf: file) else { continue }
                #expect(!String(decoding: data, as: UTF8.self).contains(account), "\(file.path) holds what the login check printed")
            }
        }
    }
}
