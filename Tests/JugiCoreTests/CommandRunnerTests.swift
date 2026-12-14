import Foundation
@testable import JugiCore
import Testing

/// A run fixture whose job runs `command` with /bin/sh. The fake `claude` stays on the PATH and says that it is logged
/// out, so a run that started it or checked its login would show.
private func commandFixture(in folder: URL, command: String, change: (inout JobSettings) -> Void = { _ in }) throws -> RunFixture {
    try RunFixture(in: folder, login: Fake.loggedOut, prompt: command) {
        $0.agent = .command
        change(&$0)
    }
}

struct CommandRunnerTests {
    @Test func aCommandThatSucceedsRecordsItsLastLineAndEverythingItPrintedInOrder() throws {
        try withTemporaryFolder { folder in
            let command = "echo first; echo 'second, on standard error' >&2; echo last; echo"
            let fixture = try commandFixture(in: folder, command: command) { $0.env = ["REPORT_TOKEN": "job-secret-value"] }
            let report = try fixture.runner().run(fixture.id, trigger: .manual)

            #expect(try fixture.outcome(of: report) == .succeeded(summary: "last"))
            guard case .recorded(let run) = report else { return }
            #expect((run.agent, run.model, run.effort) == (.command, nil, nil))
            #expect(run.sessionID == nil && run.costUSD == nil && run.tokens == nil)
            #expect(try fixture.file(.output, of: run.id) == "first\nsecond, on standard error\nlast\n\n")
            #expect(!fixture.agentStarted)

            let text = try fixture.file(.command, of: run.id)
            let record = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            #expect(record["executable"] as? String == "/bin/sh")
            #expect(record["arguments"] as? [String] == ["-c", command])
            #expect(record["cwd"] as? String == fixture.work.path)
            #expect(record["jobEnv"] as? [String] == ["REPORT_TOKEN"])
            #expect(record["shell"] as? String == "\(fixture.shell.path) -l -i")
            #expect(!text.contains("job-secret-value"))

            for file in [RunFile.events, .stderr, .precheck] {
                #expect(!FileManager.default.fileExists(atPath: fixture.store.url(of: file, in: run.id, of: fixture.id).path), "\(file)")
            }
            let runFolder = fixture.store.runFolder(run.id, of: fixture.id)
            for name in [RunFile.command, .output].map(\.rawValue) + ["run.json"] {
                let mode = try FileManager.default.attributesOfItem(atPath: runFolder.appending(component: name).path)[.posixPermissions] as? NSNumber
                #expect(mode?.intValue == 0o600, "\(name)")
            }
        }
    }

    @Test func aCommandRunsInTheWorkingFolderWithTheRunEnvironmentAndNothingOnStandardInput() throws {
        try withTemporaryFolder { folder in
            let command = #"/bin/pwd; echo "$SHELL_ONLY $GREETING ${CLAUDECODE-unset}"; echo "stdin: [$(/bin/cat)]""#
            let fixture = try commandFixture(in: folder, command: command) {
                $0.env = ["GREETING": "from-job"]
                $0.precheck = #"test "$GREETING" = from-job"#
            }
            let report = try fixture.runner(caller: ["CLAUDECODE": "1"]).run(fixture.id, trigger: .manual)
            #expect(try fixture.outcome(of: report) == .succeeded(summary: "stdin: []"))
            guard case .recorded(let run) = report else { return }
            #expect(try fixture.file(.output, of: run.id) == "\(realPath(fixture.work))\nfrom-shell from-job unset\nstdin: []\n")
        }
    }

    @Test(arguments: [
        ("echo one; echo two; echo three >&2; echo four; exit 3", Outcome.failed(exitCode: 3, message: "two / three / four")),
        ("exit 4", .failed(exitCode: 4, message: "The command exited with code 4 and printed nothing.")),
        ("echo 'half done'; kill -KILL $$", .failed(exitCode: nil, message: "half done")),
        ("kill -KILL $$", .failed(exitCode: nil, message: "The command was stopped by signal 9 and printed nothing.")),
        ("true", .succeeded(summary: "The command printed nothing.")),
        ("printf 'Sent the report.\\n\\n  \\n'", .succeeded(summary: "Sent the report.")),
    ] as [(String, Outcome)])
    func aCommandsOutcomeComesFromHowItEndedAndWhatItPrintedLast(command: String, expected: Outcome) throws {
        try withTemporaryFolder { folder in
            let fixture = try commandFixture(in: folder, command: command)
            #expect(try fixture.outcome(of: fixture.runner().run(fixture.id, trigger: .manual)) == expected)
        }
    }

    @Test func aCommandPastItsTimeLimitTimesOutWithItsWholeProcessGroup() throws {
        try withTemporaryFolder { folder in
            // The command ignores SIGTERM, so only SIGKILL stops it, and it leaves a child of its own behind.
            let fixture = try commandFixture(in: folder, command: """
                echo started
                trap '' TERM
                /bin/sleep 300 &
                echo $! > \(folder.path)/seen/child
                \(Fake.hangs)
                """)
            var limits = RunFixture.limits
            limits.agent = .seconds(2)
            let start = ContinuousClock.now
            let report = try fixture.runner(limits: limits).run(fixture.id, trigger: .manual)
            #expect(try fixture.outcome(of: report) == .timedOut)
            #expect(ContinuousClock.now - start < Fake.stopBound, "the run waited for the command")
            guard case .recorded(let run) = report else { return }
            #expect(try fixture.file(.output, of: run.id) == "started\n")
            let child = try #require(Int32(try fixture.seen("child").trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(processEnds(child), "the command's child process \(child) is still running")
        }
    }

    @Test func aFailingPrecheckBlocksACommandJobBeforeItsCommandRuns() throws {
        try withTemporaryFolder { folder in
            let fixture = try commandFixture(in: folder, command: ": > ran") {
                $0.precheck = "echo 'The SSO session has expired. Run aws sso login.' >&2; exit 1"
            }
            let report = try fixture.runner().run(fixture.id, trigger: .manual)
            guard case .blocked(let block)? = try fixture.outcome(of: report), case .recorded(let run) = report else {
                Issue.record("expected a blocked run, got \(report)")
                return
            }
            #expect(block.reason == .precheck)
            #expect(block.detail == "The SSO session has expired. Run aws sso login.")
            #expect(!FileManager.default.fileExists(atPath: fixture.work.appending(component: "ran").path))
            #expect(!fixture.store.agentStarted(in: run.id, of: fixture.id))
            #expect(!FileManager.default.fileExists(atPath: fixture.store.url(of: .output, in: run.id, of: fixture.id).path))
            guard case .needsAttention(run.id, block, _) = try fixture.status() else {
                Issue.record("expected the job to need attention")
                return
            }
        }
    }

    /// Neither the agent's absence from the PATH nor its login stops a command job.
    @Test func aCommandJobNeedsNoAgentAndChecksNoLogin() throws {
        try withTemporaryFolder { folder in
            let fixture = try commandFixture(in: folder, command: "echo done") { $0.env = ["AWS_PROFILE": "reports"] }
            let wouldRun = CommandRecord(
                executable: "/bin/sh", arguments: ["-c", "echo done"], cwd: fixture.work.path, jobEnvNames: ["AWS_PROFILE"],
                shell: "\(fixture.shell.path) -l -i"
            )
            #expect(try fixture.runner().dryRun(fixture.id, trigger: .manual) == .wouldStart(wouldRun))
            #expect(!FileManager.default.fileExists(atPath: fixture.store.runsFolder(of: fixture.id).path))
            #expect(try fixture.outcome(of: fixture.runner().run(fixture.id, trigger: .manual)) == .succeeded(summary: "done"))

            try FileManager.default.removeItem(at: fixture.bin.appending(component: "claude"))
            #expect(try fixture.outcome(of: fixture.runner().run(fixture.id, trigger: .manual)) == .succeeded(summary: "done"))
            #expect(!fixture.agentStarted)
        }
    }

    @Test func aMissingWorkingFolderEndsACommandJobsRunBeforeItStarts() throws {
        try withTemporaryFolder { folder in
            let fixture = try commandFixture(in: folder, command: "echo done")
            try FileManager.default.removeItem(at: fixture.work)
            #expect(try fixture.runner().dryRun(fixture.id, trigger: .manual) == .wouldEnd(.failed(
                exitCode: nil, message: "The working folder \(fixture.work.path) does not exist. Create it, or choose another one with jugi edit --cwd."
            )))
        }
    }

    /// It runs in a process of its own, because the command sends the signal to its parent.
    @Test func aCommandRunThatGetsSIGTERMStopsTheCommandAndIsRecordedAsInterrupted() async {
        await #expect(processExitsWith: .success) {
            try withTemporaryFolder { folder in
                let fixture = try commandFixture(in: folder, command: "kill -TERM $PPID; \(Fake.hangs)")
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
}
