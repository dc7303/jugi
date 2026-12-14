import Foundation
@testable import JugiCore
import Testing

private let fireTime = utc("2026-12-08T10:00:00Z")

@Test func aRunThatSucceedsRecordsItsSummarySessionCostAndFiles() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder) {
            $0.model = "haiku"
            $0.effort = "low"
            $0.env = ["GH_TOKEN": "job-secret-value"]
        }
        var startedRecords: [Run] = []
        var statusWhileRunning: JobStatus?
        let report = try fixture.runner().run(fixture.id, trigger: .manual) { run in
            startedRecords.append(run)
            statusWhileRunning = try? fixture.status()
        }

        #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
        guard case .recorded(let run) = report else { return }
        #expect(run.sessionID == "session-1")
        #expect(run.costUSD == 0.25)
        #expect((run.agent, run.model, run.effort) == (.claude, "haiku", "low"))
        #expect(run.startedAt == RunFixture.clock && run.endedAt == RunFixture.clock)
        #expect(run.pid == getpid())

        #expect(startedRecords.count == 1 && startedRecords.first?.outcome == nil)
        #expect(statusWhileRunning == .running(startedRecords[0]))
        #expect(try fixture.status() == .idle(
            last: LastRun(runID: run.id, outcome: .succeeded(summary: "Summarized 3 pull requests."), endedAt: RunFixture.clock),
            nextFire: utc("2026-12-08T11:00:00Z")
        ))

        #expect(try fixture.seen("stdin") == RunFixture.prompt)
        #expect(try fixture.seen("cwd").trimmingCharacters(in: .newlines) == realPath(fixture.work))
        #expect(try fixture.file(.events, of: run.id).hasPrefix(Fake.initEvent + "\n"))
        #expect(try fixture.file(.stderr, of: run.id) == "")

        let command = try fixture.file(.command, of: run.id)
        let record = try #require(try JSONSerialization.jsonObject(with: Data(command.utf8)) as? [String: Any])
        #expect(record["executable"] as? String == fixture.bin.appending(component: "claude").path)
        #expect(record["cwd"] as? String == fixture.work.path)
        #expect(record["jobEnv"] as? [String] == ["GH_TOKEN"])
        #expect(record["shell"] as? String == "\(fixture.shell.path) -l -i")
        #expect((record["arguments"] as? [String])?.prefix(4) == ["-p", "--output-format", "stream-json", "--verbose"])
        #expect(!command.contains("job-secret-value"))
        #expect(!command.contains("from-shell"))
        for name in RunFile.allCases.map(\.rawValue) + ["run.json"] where name != RunFile.precheck.rawValue {
            let mode = try FileManager.default.attributesOfItem(atPath: fixture.store.runFolder(run.id, of: fixture.id).appending(component: name).path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600, "\(name)")
        }
    }
}

@Test func theRunEnvironmentIsTheLoginShellsAndTheJobsAndNeverTheCallers() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder) { $0.env = ["GREETING": "from-job", "JOB_ONLY": "1"] }
        setenv("JUGI_TEST_CALLER_ONLY", "1", 1)
        let caller = ["CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "SSH_AUTH_SOCK": "/tmp/agent.sock", "TMPDIR": "/caller/tmp/"]
        let report = try fixture.runner(caller: caller).run(fixture.id, trigger: .manual)
        #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))

        let names = Set(try fixture.seen("env").split(separator: "\n").map(String.init))
        for expected in ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "PATH", "SSH_AUTH_SOCK", "SHELL_ONLY", "GREETING", "JOB_ONLY", "LANG"] {
            #expect(names.contains(expected), "\(expected) is missing")
        }
        for leaked in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "JUGI_TEST_CALLER_ONLY", "OLDPWD"] {
            #expect(!names.contains(leaked), "\(leaked) leaked into the run")
        }
        #expect(try fixture.seen("greeting") == "from-job")
    }
}

@Test(arguments: [
    // The shell's own bookkeeping goes, LANG is set when no locale variable is, and the job's env wins.
    (["PATH": "/bin", "PWD": "/x", "OLDPWD": "/y", "SHLVL": "2", "_": "/usr/bin/env"], [:],
     ["PATH": "/bin", "LANG": "en_US.UTF-8"]),
    (["PATH": "/bin", "LC_ALL": "C"], [:], ["PATH": "/bin", "LC_ALL": "C"]),
    (["PATH": "/bin", "LC_CTYPE": "UTF-8"], [:], ["PATH": "/bin", "LC_CTYPE": "UTF-8"]),
    (["PATH": "/bin", "LANG": "ko_KR.UTF-8"], ["LANG": "C"], ["PATH": "/bin", "LANG": "C"]),
    (["PATH": "/bin", "GH_CONFIG_DIR": "/shell"], ["GH_CONFIG_DIR": "/job", "PWD": "/job-pwd"],
     ["PATH": "/bin", "GH_CONFIG_DIR": "/job", "PWD": "/job-pwd", "LANG": "en_US.UTF-8"]),
] as [([String: String], [String: String], [String: String])])
func theRunEnvironmentRules(shell: [String: String], job: [String: String], expected: [String: String]) {
    #expect(RunEnvironment(shell: shell, shellMode: "/bin/zsh -l -i", job: job).variables == expected)
}

@Test func theExecutableIsFoundOnThePathOfTheRunEnvironment() throws {
    try withTemporaryFolder { folder in
        let first = folder.appending(component: "first", directoryHint: .isDirectory)
        let second = folder.appending(component: "second", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: first.appending(component: "claude"), withIntermediateDirectories: true)
        try write("not executable", to: second.appending(component: "notes"))
        try executable(shell: "exit 0", at: second.appending(component: "claude"))
        let environment = RunEnvironment(shell: ["PATH": "relative:\(first.path):\(second.path)"], shellMode: "test", job: [:])
        #expect(environment.executable(named: "claude") == second.appending(component: "claude").path)
        #expect(environment.executable(named: "notes") == nil)
        #expect(environment.executable(named: "codex") == nil)
    }
}

@Test func anAgentThatIsNotLoggedInBlocksTheRunBeforeItStarts() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: Fake.loggedOut)
        let report = try fixture.runner().run(fixture.id, trigger: .manual)
        guard case .blocked(let block)? = try fixture.outcome(of: report) else {
            Issue.record("expected a blocked run, got \(report)")
            return
        }
        #expect(block.reason == .authentication)
        #expect(block.on == "Claude Code")
        #expect(block.detail == "claude auth status --json says it is not logged in.")
        #expect(block.fix == "Log in with claude auth login, or run claude and use /login.")
        #expect(!fixture.agentStarted)
        guard case .recorded(let run) = report else { return }
        #expect(run.costUSD == nil && run.sessionID == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.url(of: .command, in: run.id, of: fixture.id).path))
        guard case .needsAttention(run.id, block, _) = try fixture.status() else {
            Issue.record("expected the job to need attention")
            return
        }
    }
}

@Test(arguments: [
    "echo 'not json'; exit 0", "echo 'error: unknown command auth' >&2; exit 2", "exec /bin/sleep 60", "exec 1>&-; exec /bin/sleep 60",
])
func aLoginCheckThatGivesNoAnswerDoesNotBlockTheRun(login: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: login)
        var limits = RunFixture.limits
        // Longer than the malware scanner's delay of a new script's first start, so the check gets to close its output.
        limits.loginCheck = .seconds(5)
        // Longer than the bound below, so that only the login check's own limit can meet it.
        limits.shell = .seconds(60)
        limits.precheck = .seconds(60)
        limits.agent = .seconds(60)
        let start = ContinuousClock.now
        let report = try fixture.runner(limits: limits).run(fixture.id, trigger: .manual)
        #expect(ContinuousClock.now - start < .seconds(45), "the run waited for the login check to end by itself")
        #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
    }
}

@Test func aBlockedReportBlocksTheRunOnTheNamedPlatform() throws {
    try withTemporaryFolder { folder in
        let longName = "GitHub CLI, which asked for gh auth login because no host is logged in and no token is in the environment"
        let fixture = try RunFixture(in: folder, agent: Fake.prints(
            Fake.initEvent,
            Fake.result(text: "blocked", report: Fake.report("blocked", reason: "authentication", on: "  \(longName) ", summary: "gh asked for gh auth login."))
        ))
        let report = try fixture.runner().run(fixture.id, trigger: .manual)
        #expect(try fixture.outcome(of: report) == .blocked(Block(
            reason: .authentication, on: String(longName.prefix(80)),
            detail: "gh asked for gh auth login."
        )))
        guard case .needsAttention = try fixture.status() else {
            Issue.record("expected the job to need attention")
            return
        }
    }
}

@Test func anAgentThatExitsWithoutAResultFailsWithItsExitCodeAndStandardError() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, agent: """
            \(Fake.prints(Fake.initEvent))
            echo 'loading plugins' >&2
            echo 'panic: the model server closed the connection' >&2
            exit 3
            """)
        let report = try fixture.runner().run(fixture.id, trigger: .manual)
        guard case .failed(let code, let message)? = try fixture.outcome(of: report) else {
            Issue.record("expected a failed run, got \(report)")
            return
        }
        #expect(code == 3)
        #expect(message.contains("exited with code 3"))
        #expect(message.contains("panic: the model server closed the connection"))
        guard case .recorded(let run) = report else { return }
        #expect(run.sessionID == "session-1")
        #expect(try fixture.file(.stderr, of: run.id).contains("loading plugins"))
    }
}

@Test func anAgentPastItsTimeLimitIsStoppedWithItsWholeProcessGroup() throws {
    try withTemporaryFolder { folder in
        // The agent ignores SIGTERM, so only SIGKILL stops it, and it leaves a child of its own behind.
        let fixture = try RunFixture(in: folder, agent: """
            \(Fake.prints(Fake.initEvent))
            trap '' TERM
            /bin/sleep 300 &
            echo $! > \(folder.path)/seen/child
            \(Fake.hangs)
            """)
        var limits = RunFixture.limits
        limits.agent = .seconds(2)
        let start = ContinuousClock.now
        let report = try fixture.runner(limits: limits).run(fixture.id, trigger: .manual)
        let took = ContinuousClock.now - start
        #expect(try fixture.outcome(of: report) == .timedOut)
        #expect(took < Fake.stopBound, "the run waited for the agent")
        guard case .recorded(let run) = report else { return }
        #expect(run.sessionID == "session-1")
        let child = try #require(Int32(try fixture.seen("child").trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(processEnds(child), "the agent's child process \(child) is still running")
    }
}

/// Every `timeoutMinutes` that a job file may hold runs, up to `Int.max`. It runs in a process of its own, because a
/// limit that overflows stops the process. The exit code names the value that failed.
@Test func anAgentRunsUnderEveryTimeLimitAJobMayHave() async {
    await #expect(processExitsWith: .success) {
        for (index, minutes) in [35_791_394, 35_791_395, Int.max / 60 + 1, Int.max].enumerated() {
            try withTemporaryFolder { folder in
                let fixture = try RunFixture(in: folder) { $0.timeoutMinutes = minutes }
                var limits = RunFixture.limits
                limits.agent = nil
                let report = try fixture.runner(limits: limits).run(fixture.id, trigger: .manual)
                guard try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests.") else { exit(Int32(10 + index)) }
            }
        }
    }
}

/// The agent gets the job's minutes, up to the longest wait the kernel's timer takes.
@Test(arguments: [(1, 60), (35_791_394, 2_147_483_640), (35_791_395, 2_147_483_647), (Int.max, 2_147_483_647)])
func theAgentsLimitIsTheJobsMinutesUpToTheLongestWait(minutes: Int, seconds: Int) {
    #expect(Runner.agentLimit(minutes: minutes) == .seconds(seconds))
}

private let blockedOnGitHub = Fake.result(text: "blocked", report: Fake.report("blocked", reason: "authentication", on: "GitHub CLI", summary: "Run gh auth login."))
private let completed = Fake.result(text: "done", report: Fake.report("completed", summary: "Done."))

/// A block that the agent reported stands however its process ends after it. The last result counts.
@Test(arguments: [
    ([blockedOnGitHub], Outcome.blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "Run gh auth login."))),
    ([completed], .timedOut),
    ([blockedOnGitHub, completed], .timedOut),
] as [([String], Outcome)])
func anAgentThatHangsAfterItsResultIsStoppedAtItsLimit(results: [String], expected: Outcome) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, agent: "printf '%s\\n' '\(Fake.initEvent)' " + results.map { "'\($0)'" }.joined(separator: " ") + "\nexec /bin/sleep 30")
        var limits = RunFixture.limits
        limits.agent = .seconds(2)
        #expect(try fixture.outcome(of: fixture.runner(limits: limits).run(fixture.id, trigger: .manual)) == expected)
    }
}

/// It runs in a process of its own, because the fake agent sends the signal to its parent.
@Test func anAgentThatReportedABlockStaysBlockedWhenTheRunIsInterrupted() async {
    await #expect(processExitsWith: .success) {
        try withTemporaryFolder { folder in
            let fixture = try RunFixture(in: folder, agent: "\(Fake.prints(Fake.initEvent, blockedOnGitHub))\nkill -TERM $PPID\nexec /bin/sleep 30")
            var runner = try fixture.runner()
            runner.stopsOnSignals = true
            guard case .recorded(let run) = try runner.run(fixture.id, trigger: .manual), case .blocked(let block)? = run.outcome,
                  block.on == "GitHub CLI", try fixture.store.loadRun(run.id, of: fixture.id) == run else { exit(3) }
        }
    }
}

@Test func aRunWhileAnotherHoldsTheLockIsRecordedAsSkipped() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        try FileManager.default.createDirectory(at: fixture.store.runsFolder(of: fixture.id), withIntermediateDirectories: true)
        let other = try OtherProcess.holdingLock(on: fixture.store.lock(of: fixture.id).url)
        defer { other.stop() }
        let report = try fixture.runner().run(fixture.id, trigger: .scheduled(for: fireTime))
        #expect(try fixture.outcome(of: report) == .skipped(.overlap))
        #expect(!fixture.agentStarted)
    }
}

@Test func aSecondClaimOfTheSameFireTimeRunsNothing() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let runner = try fixture.runner()
        let first = try runner.run(fixture.id, trigger: .scheduled(for: fireTime))
        #expect(try fixture.outcome(of: first) == .succeeded(summary: "Summarized 3 pull requests."))
        try FileManager.default.removeItem(at: fixture.seen.appending(component: "started"))

        #expect(try runner.run(fixture.id, trigger: .scheduled(for: fireTime)) == .notStarted(.alreadyClaimed))
        #expect(!fixture.agentStarted)
        #expect(try fixture.store.runIDs(of: fixture.id) == [.scheduled(for: fireTime)])
    }
}

@Test func aScheduledRunOfAPausedJobRunsNothingButAManualRunDoes() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        _ = try fixture.store.pauseJob(fixture.id, now: RunFixture.addedAt)
        #expect(try fixture.runner().run(fixture.id, trigger: .scheduled(for: fireTime)) == .notStarted(.paused))
        #expect(try fixture.store.runIDs(of: fixture.id) == [])
        #expect(try fixture.outcome(of: fixture.runner().run(fixture.id, trigger: .manual)) == .succeeded(summary: "Summarized 3 pull requests."))
    }
}

@Test func aScheduledRunAfterANewerRunIsRecordedAsStale() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let manualStart = utc("2026-12-08T10:00:20Z")
        let manual = Run(
            id: .manual(startedAt: manualStart), jobID: fixture.id, trigger: .manual, startedAt: manualStart,
            ending: .init(at: utc("2026-12-08T10:00:25Z"), outcome: .succeeded(summary: "Done by hand.")), agent: .claude
        )
        #expect(try fixture.store.claimRun(manual.id, of: fixture.id) == .claimed)
        try fixture.store.saveRun(manual)

        let report = try fixture.runner().run(fixture.id, trigger: .scheduled(for: fireTime))
        #expect(try fixture.outcome(of: report) == .skipped(.stale))
        #expect(!fixture.agentStarted)
        #expect(try fixture.status() == .idle(
            last: LastRun(runID: manual.id, outcome: .succeeded(summary: "Done by hand."), endedAt: utc("2026-12-08T10:00:25Z")),
            nextFire: utc("2026-12-08T11:00:00Z")
        ))
    }
}

/// A run that loaded the job before `jugi rm` and claims after `rm` finished must leave `rm` finished.
@Test func aRunThatClaimsAfterRmFinishedLeavesNothingBehind() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let job = try fixture.store.loadJob(fixture.id)
        try fixture.store.removeJob(fixture.id)
        for trigger in [Trigger.manual, .scheduled(for: fireTime)] {
            #expect(try fixture.runner().start(job, trigger: trigger) { _ in } == .notStarted(.jobGone))
            #expect(!FileManager.default.fileExists(atPath: fixture.store.runsFolder(of: fixture.id).path))
            #expect(!FileManager.default.fileExists(atPath: fixture.store.jobFolder(fixture.id).path))
        }
        #expect(!fixture.agentStarted)
        #expect(throws: JugiError.jobNotFound(fixture.id)) { try fixture.store.removeJob(fixture.id) }
    }
}

/// `jugi rm` deletes `job.json` and then `prompt.md`. A run that reads the job just before that and looks for the
/// prompt just after must say that there is no such job, as every run whose job is gone does. Each round removes a
/// paused job while a scheduled run of it starts, which then stops after reading the job and its prompt.
@Test func aRunThatRacesJugiRmFindsTheJobOrNoJobButNeverAJobWithoutAPrompt() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let store = fixture.store
        let rounds = 200
        let go = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        Thread {
            for round in 0..<rounds {
                go.wait()
                try? store.removeJob(JobID("job-\(round)"))
                done.signal()
            }
        }.start()
        let runner = try fixture.runner()
        var withoutPrompt = 0
        for round in 0..<rounds {
            let id = try JobID("job-\(round)")
            _ = try store.addJob(id, settings: JobSettings(name: "Race", schedule: .hourly, cwd: fixture.work.path), prompt: "Race.", now: RunFixture.addedAt, calendar: utcCalendar)
            _ = try store.pauseJob(id, now: RunFixture.addedAt)
            go.signal()
            do {
                if round.isMultiple(of: 2) {
                    _ = try runner.run(id, trigger: .scheduled(for: fireTime))
                } else {
                    _ = try runner.dryRun(id, trigger: .scheduled(for: fireTime))
                }
            } catch JugiError.jobNotFound {
            } catch JugiError.missingPrompt {
                withoutPrompt += 1
            }
            done.wait()
        }
        #expect(withoutPrompt == 0, "\(withoutPrompt) of \(rounds) runs said that the job had no prompt")
    }
}

@Test func aRunWhoseJobIsGoneKeepsWhatAnotherRunPutInTheRunsFolder() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let job = try fixture.store.loadJob(fixture.id)
        try fixture.store.removeJob(fixture.id)
        let other = RunID.scheduled(for: utc("2026-12-08T09:00:00Z"))
        #expect(try fixture.store.claimRun(other, of: fixture.id) == .claimed)

        #expect(try fixture.runner().start(job, trigger: .manual) { _ in } == .notStarted(.jobGone))
        #expect(try fixture.store.runIDs(of: fixture.id) == [other])
        // It held the lock, so it deleted the lock file it had created.
        #expect(!FileManager.default.fileExists(atPath: fixture.store.lock(of: fixture.id).url.path))
    }
}

@Test func aRunWhoseJobIsGoneDeletesNoLockFileItDoesNotHold() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let job = try fixture.store.loadJob(fixture.id)
        try fixture.store.removeJob(fixture.id)
        let lock = fixture.store.lock(of: fixture.id).url

        // Another process holds the lock, as jugi rm does while it deletes.
        try FileManager.default.createDirectory(at: fixture.store.runsFolder(of: fixture.id), withIntermediateDirectories: true)
        let holder = try OtherProcess.holdingLock(on: lock)
        #expect(try fixture.runner().start(job, trigger: .manual) { _ in } == .notStarted(.jobGone))
        holder.stop()
        #expect(try fixture.store.runIDs(of: fixture.id) == [])
        #expect(FileManager.default.fileExists(atPath: lock.path))

        // Taking the lock fails with a file-system error.
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        #expect(try fixture.runner().start(job, trigger: .manual) { _ in } == .notStarted(.jobGone))
        #expect(try fixture.store.runIDs(of: fixture.id) == [])
        #expect(FileManager.default.fileExists(atPath: lock.path))
        #expect(!fixture.agentStarted)
    }
}

/// `jugi rm` deletes the runs folder, so a claim made while or after it runs can fail. The run then says that there
/// is no such job, as it does when it cannot take the lock, and touches nothing.
@Test func aClaimThatFailsAfterTheJobIsGoneRunsNothing() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let job = try fixture.store.loadJob(fixture.id)
        // A file where the runs folder goes makes every claim fail.
        let runs = fixture.store.runsFolder(of: fixture.id)
        try write("in the way", to: runs)
        #expect(throws: JugiError.self) { try fixture.runner().start(job, trigger: .manual) { _ in } }

        try FileManager.default.removeItem(at: runs)
        try fixture.store.removeJob(fixture.id)
        try write("in the way", to: runs)
        for trigger in [Trigger.manual, .scheduled(for: fireTime)] {
            #expect(try fixture.runner().start(job, trigger: trigger) { _ in } == .notStarted(.jobGone))
        }
        #expect(try String(contentsOf: runs, encoding: .utf8) == "in the way")
        #expect(!fixture.agentStarted)
    }
}

@Test func aFileSystemErrorWhileTakingTheLockOfAJobThatExistsIsAnError() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        try FileManager.default.createDirectory(at: fixture.store.lock(of: fixture.id).url, withIntermediateDirectories: true)
        #expect(throws: JugiError.self) { try fixture.runner().run(fixture.id, trigger: .manual) }
        #expect(!fixture.agentStarted)
    }
}

/// A job added again under the same id between the reload and the cleanup keeps its definition.
@Test func discardingAClaimNeverTouchesTheJobDefinition() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let run = RunID.manual(startedAt: RunFixture.clock)
        #expect(try fixture.store.claimRun(run, of: fixture.id) == .claimed)
        let held = try #require(try fixture.store.lock(of: fixture.id).tryAcquire())
        try fixture.store.discardClaim(run, of: fixture.id, holding: held)
        held.release()
        #expect(try fixture.store.loadJob(fixture.id).settings.name == "Daily report")
        #expect(try fixture.store.loadPrompt(fixture.id) == RunFixture.prompt)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.runsFolder(of: fixture.id).path))
    }
}

@Test func aFailingPrecheckBlocksTheRunWithItsLastLineAndKeepsItsOutput() throws {
    try withTemporaryFolder { folder in
        let precheck = "echo checking GitHub; echo 'gh: You are not logged into any GitHub hosts.' >&2; exit 1"
        let fixture = try RunFixture(in: folder) { $0.precheck = precheck }
        let report = try fixture.runner().run(fixture.id, trigger: .manual)
        guard case .blocked(let block)? = try fixture.outcome(of: report), case .recorded(let run) = report else {
            Issue.record("expected a blocked run, got \(report)")
            return
        }
        #expect(block.reason == .precheck)
        #expect(block.detail == "gh: You are not logged into any GitHub hosts.")
        #expect(block.on == String(precheck.prefix(80)))
        #expect(try fixture.file(.precheck, of: run.id) == "checking GitHub\ngh: You are not logged into any GitHub hosts.\n")
        #expect(!fixture.agentStarted)
    }
}

@Test func aPrecheckThatPassesRunsInTheWorkingFolderWithTheRunEnvironment() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder) {
            $0.precheck = #"test "$SHELL_ONLY" = from-shell && test -z "${CLAUDECODE-}" && test -f marker"#
        }
        try write("", to: fixture.work.appending(component: "marker"))
        let report = try fixture.runner(caller: ["CLAUDECODE": "1"]).run(fixture.id, trigger: .manual)
        #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
    }
}

@Test func aMissingWorkingFolderFailsTheRunAndNamesTheFolder() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        try FileManager.default.removeItem(at: fixture.work)
        let report = try fixture.runner().run(fixture.id, trigger: .manual)
        guard case .failed(nil, let message)? = try fixture.outcome(of: report) else {
            Issue.record("expected a failed run, got \(report)")
            return
        }
        #expect(message.contains(fixture.work.path))
        #expect(!fixture.agentStarted)
    }
}

@Test func anAgentMissingFromThePathFailsTheRun() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        try FileManager.default.removeItem(at: fixture.bin.appending(component: "claude"))
        guard case .failed(nil, let message)? = try fixture.outcome(of: fixture.runner().run(fixture.id, trigger: .manual)) else {
            Issue.record("expected a failed run")
            return
        }
        #expect(message.hasPrefix("claude is not on the PATH of your login shell."))
    }
}

@Test func aDryRunPrintsTheCommandAndWritesNothing() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder) { $0.env = ["GH_CONFIG_DIR": "/empty"] }
        guard case .wouldStart(let command) = try fixture.runner().dryRun(fixture.id, trigger: .manual) else {
            Issue.record("expected the dry run to start the agent")
            return
        }
        #expect(command.executable == fixture.bin.appending(component: "claude").path)
        #expect(command.cwd == fixture.work.path)
        #expect(command.jobEnvNames == ["GH_CONFIG_DIR"])
        #expect(!fixture.agentStarted)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.runsFolder(of: fixture.id).path))

        let loggedOut = try RunFixture(in: folder.appending(component: "logged-out"), login: Fake.loggedOut)
        guard case .wouldEnd(.blocked(let block)) = try loggedOut.runner().dryRun(loggedOut.id, trigger: .manual) else {
            Issue.record("expected the dry run to be blocked")
            return
        }
        #expect(block.on == "Claude Code")
    }
}

@Test func aLoginShellThatFailsFailsTheRunAndSaysWhatToCheck() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, shell: "echo 'zsh: command not found: brew' >&2; exit 3")
        guard case .failed(nil, let message)? = try fixture.outcome(of: fixture.runner().run(fixture.id, trigger: .manual)) else {
            Issue.record("expected a failed run")
            return
        }
        #expect(message.hasPrefix("jugi could not read the environment of your login shell: \(fixture.shell.path) -l -i exited with code 3"))
        #expect(message.contains("\(fixture.shell.path) -l exited with code 3"))
        #expect(message.hasSuffix("Check that \(fixture.shell.path) -l -i -c true finishes by itself in a terminal."))
        #expect(!fixture.agentStarted)
    }
}

/// `jugi run` stops the agent and records the run as interrupted when it gets SIGTERM. It runs in a process of its
/// own, because the fake agent sends the signal to its parent.
@Test func aRunThatGetsSIGTERMStopsTheAgentAndRecordsThatItWasInterrupted() async {
    await #expect(processExitsWith: .success) {
        try withTemporaryFolder { folder in
            let fixture = try RunFixture(in: folder, agent: "kill -TERM $PPID\n\(Fake.hangs)")
            var runner = try fixture.runner()
            runner.stopsOnSignals = true
            let start = ContinuousClock.now
            let report = try runner.run(fixture.id, trigger: .manual)
            guard ContinuousClock.now - start < Fake.stopBound else { exit(2) }
            guard case .recorded(let run) = report, run.outcome == Runner.interrupted,
                  try fixture.store.loadRun(run.id, of: fixture.id) == run else { exit(3) }
        }
    }
}

/// Nothing that a step leaves running may outlive it, or it could write into a run whose record is final.
@Test(arguments: ["login shell", "login check", "precheck", "agent"])
func whatAStepLeavesInItsProcessGroupEndsWithTheStep(step: String) throws {
    try withTemporaryFolder { folder in
        let leave = "/bin/sleep 30 & echo $! > \(folder.path)/seen/left"
        let fixture = try RunFixture(
            in: folder,
            login: step == "login check" ? "\(leave)\n\(Fake.loggedIn)" : Fake.loggedIn,
            agent: step == "agent" ? "\(leave)\n\(Fake.succeeds)" : Fake.succeeds,
            shell: step == "login shell" ? leave : ""
        ) { if step == "precheck" { $0.precheck = leave } }
        let report = try fixture.runner().run(fixture.id, trigger: .manual)
        #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
        let left = try #require(Int32(try fixture.seen("left").trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(processEnds(left), "the process \(left) that the \(step) left is still running")
    }
}

private func realPath(_ url: URL) -> String {
    guard let resolved = realpath(url.path, nil) else { return url.path }
    defer { free(resolved) }
    return String(cString: resolved)
}
