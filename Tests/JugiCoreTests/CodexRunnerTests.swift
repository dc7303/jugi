import Foundation
@testable import JugiCore
import Testing

private let loggedIn = "echo 'Logged in using ChatGPT' >&2; exit 0"
private let loggedOut = "echo 'Not logged in' >&2; exit 1"
private let threadStarted = #"{"type":"thread.started","thread_id":"thread-1"}"#

private func message(_ text: String) -> String {
    let quoted = String(decoding: try! JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed), as: UTF8.self)
    return #"{"type":"item.completed","item":{"type":"agent_message","text":\#(quoted)}}"#
}

private func report(_ outcome: String, reason: String = "none", on: String = "", summary: String) -> String {
    #"{"outcome":"\#(outcome)","blocked_reason":"\#(reason)","blocked_on":"\#(on)","summary":"\#(summary)"}"#
}

private let succeeds = Fake.prints(threadStarted, message(report("completed", summary: "Summarized 3 pull requests.")))

/// A run fixture whose job runs a fake `codex`. `login` and `agent` are shell code for `codex login status` and
/// for a run. The fake also writes the arguments it got, one per line, to `seen/arguments`.
private func codexFixture(
    in folder: URL, login: String = loggedIn, agent: String = succeeds, change: (inout JobSettings) -> Void = { _ in }
) throws -> RunFixture {
    let fixture = try RunFixture(in: folder) {
        $0.agent = .codex
        change(&$0)
    }
    try executable(shell: """
        if [ "$1" = login ]; then
        \(login)
        fi
        : > \(fixture.seen.path)/started
        /bin/cat > \(fixture.seen.path)/stdin
        printf '%s\\n' "$@" > \(fixture.seen.path)/arguments
        \(agent)
        """, at: fixture.bin.appending(component: "codex"))
    return fixture
}

struct CodexRunnerTests {
    @Test func aCodexRunThatSucceedsRecordsItsSummaryThreadAndCommand() throws {
        try withTemporaryFolder { folder in
            let fixture = try codexFixture(in: folder) {
                $0.model = "gpt-test"
                $0.effort = "low"
            }
            let report = try fixture.runner().run(fixture.id, trigger: .manual)
            #expect(try fixture.outcome(of: report) == .succeeded(summary: "Summarized 3 pull requests."))
            guard case .recorded(let run) = report else { return }
            #expect(run.sessionID == "thread-1")
            #expect(run.costUSD == nil)
            #expect((run.agent, run.model, run.effort) == (.codex, "gpt-test", "low"))
            let stdin = try fixture.seen("stdin")
            #expect(stdin.hasPrefix(Report.instruction) && stdin.contains(#""Codex sandbox""#) && stdin.hasSuffix("\n\nTask:\n" + RunFixture.prompt))

            let record = try #require(try JSONSerialization.jsonObject(with: Data(fixture.file(.command, of: run.id).utf8)) as? [String: Any])
            #expect(record["executable"] as? String == fixture.bin.appending(component: "codex").path)
            let arguments = try #require(record["arguments"] as? [String])
            #expect(arguments.prefix(3) == ["exec", "--json", "--skip-git-repo-check"])
            #expect(try fixture.seen("arguments") == arguments.joined(separator: "\n") + "\n")

            let schema = try #require(arguments.firstIndex(of: "--output-schema").map { arguments[$0 + 1] })
            #expect(schema == fixture.store.runFolder(run.id, of: fixture.id).appending(component: "report-schema.json").path)
            #expect(try String(contentsOfFile: schema, encoding: .utf8) == Report.schema.serialized(expandedLevels: 0))
        }
    }

    @Test func aCodexThatIsNotLoggedInBlocksTheRunBeforeItStarts() throws {
        try withTemporaryFolder { folder in
            let fixture = try codexFixture(in: folder, login: loggedOut)
            let report = try fixture.runner().run(fixture.id, trigger: .manual)
            guard case .blocked(let block)? = try fixture.outcome(of: report), case .recorded(let run) = report else {
                Issue.record("expected a blocked run, got \(report)")
                return
            }
            #expect(block.reason == .authentication)
            #expect(block.on == "Codex")
            #expect(!fixture.agentStarted)
            #expect(!FileManager.default.fileExists(atPath: fixture.store.url(of: .command, in: run.id, of: fixture.id).path))
            guard case .needsAttention(run.id, block, _) = try fixture.status() else {
                Issue.record("expected the job to need attention")
                return
            }
        }
    }

    /// codex login status answers on standard error, so an answer on standard output decides nothing.
    @Test func theLoginCheckReadsOnlyStandardError() throws {
        try withTemporaryFolder { folder in
            let loggedInOnError = try codexFixture(
                in: folder.appending(component: "logged-in"), login: "echo 'Not logged in'; echo 'Logged in using ChatGPT' >&2; exit 0"
            )
            #expect(try loggedInOnError.outcome(of: loggedInOnError.runner().run(loggedInOnError.id, trigger: .manual))
                == .succeeded(summary: "Summarized 3 pull requests."))

            let loggedOutOnError = try codexFixture(
                in: folder.appending(component: "logged-out"), login: "echo 'Logged in using ChatGPT'; echo 'Not logged in' >&2; exit 1"
            )
            let report = try loggedOutOnError.runner().run(loggedOutOnError.id, trigger: .manual)
            guard case .blocked(let block)? = try loggedOutOnError.outcome(of: report) else {
                Issue.record("expected a blocked run, got \(report)")
                return
            }
            #expect(block.on == "Codex")
            #expect(!loggedOutOnError.agentStarted)
        }
    }

    @Test func aBlockedReportBlocksTheRunOnTheNamedPlatform() throws {
        try withTemporaryFolder { folder in
            let fixture = try codexFixture(in: folder, agent: Fake.prints(
                threadStarted,
                message(report("blocked", reason: "authentication", on: "GitHub CLI", summary: "gh asked for gh auth login."))
            ))
            let report = try fixture.runner().run(fixture.id, trigger: .manual)
            #expect(try fixture.outcome(of: report) == .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login.")))
            guard case .needsAttention = try fixture.status() else {
                Issue.record("expected the job to need attention")
                return
            }
        }
    }

    @Test func aCodexThatExitsWithoutAResultFailsWithItsExitCodeAndStandardError() throws {
        try withTemporaryFolder { folder in
            let fixture = try codexFixture(in: folder, agent: """
                \(Fake.prints(threadStarted))
                echo 'Reading prompt from stdin...' >&2
                echo 'Error: the model server closed the connection' >&2
                exit 3
                """)
            let report = try fixture.runner().run(fixture.id, trigger: .manual)
            #expect(try fixture.outcome(of: report) == .failed(
                exitCode: 3,
                message: "codex exited with code 3 without a result. stderr.log ends with: Reading prompt from stdin... / Error: the model server closed the connection"
            ))
            guard case .recorded(let run) = report else { return }
            #expect(run.sessionID == "thread-1")
        }
    }

    @Test func aCodexPastItsTimeLimitTimesOutAndKeepsItsSession() throws {
        try withTemporaryFolder { folder in
            let fixture = try codexFixture(in: folder, agent: """
                \(Fake.prints(threadStarted))
                trap '' TERM
                \(Fake.hangs)
                """)
            var limits = RunFixture.limits
            limits.agent = .seconds(2)
            let start = ContinuousClock.now
            let report = try fixture.runner(limits: limits).run(fixture.id, trigger: .manual)
            #expect(try fixture.outcome(of: report) == .timedOut)
            #expect(ContinuousClock.now - start < Fake.stopBound, "the run waited for the agent")
            guard case .recorded(let run) = report else { return }
            #expect(run.sessionID == "thread-1")
        }
    }

    @Test func aDryRunOfACodexJobPrintsTheCommandAndWritesNothing() throws {
        try withTemporaryFolder { folder in
            let fixture = try codexFixture(in: folder)
            guard case .wouldStart(let command) = try fixture.runner().dryRun(fixture.id, trigger: .manual) else {
                Issue.record("expected the dry run to start the agent")
                return
            }
            #expect(command.executable == fixture.bin.appending(component: "codex").path)
            #expect(command.arguments.prefix(3) == ["exec", "--json", "--skip-git-repo-check"])
            #expect(!fixture.agentStarted)
            #expect(!FileManager.default.fileExists(atPath: fixture.store.runsFolder(of: fixture.id).path))

            let notLoggedIn = try codexFixture(in: folder.appending(component: "logged-out"), login: loggedOut)
            guard case .wouldEnd(.blocked(let block)) = try notLoggedIn.runner().dryRun(notLoggedIn.id, trigger: .manual) else {
                Issue.record("expected the dry run to be blocked")
                return
            }
            #expect(block.reason == .authentication)
            #expect(block.on == "Codex")
        }
    }
}
