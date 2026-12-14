import Foundation
@testable import JugiCore
import Testing

private let codex = try! #require(Agent.codex.adapter)
private let jobID = try! JobID("daily-report")
private let folder = URL(fileURLWithPath: "/runs/daily-report/20261208T100000Z-s", isDirectory: true)
private let schemaArguments = ["--output-schema", "/runs/daily-report/20261208T100000Z-s/report-schema.json"]
/// What jugi adds to a block on Codex's sandbox for a job that leaves the mode to Codex. CodexSandboxTests has the rest.
private let sandboxFix = "Codex allows writes and the network only in workspace-write, so first run jugi edit daily-report --permission workspace-write. For the network, run jugi edit daily-report --add-extra-arg=-c --add-extra-arg=sandbox_workspace_write.network_access=true. To write in another folder, run jugi edit daily-report --add-extra-arg=--add-dir --add-extra-arg=<folder>."

private func job(_ change: (inout JobSettings) -> Void = { _ in }) -> JobSettings {
    var settings = JobSettings(name: "Daily report", schedule: .hourly, cwd: "/work")
    change(&settings)
    return settings
}

private let threadStarted = #"{"type":"thread.started","thread_id":"thread-1"}"#
private let retry = #"{"type":"error","message":"Reconnecting... 1/5 (stream disconnected before completion)"}"#
private let unauthorizedRetry = #"{"type":"error","message":"Reconnecting... 1/5 (unexpected status 401 Unauthorized: Missing bearer or basic authentication in header)"}"#

private func message(_ text: String) -> String {
    let quoted = String(decoding: try! JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed), as: UTF8.self)
    return #"{"type":"item.completed","item":{"type":"agent_message","text":\#(quoted)}}"#
}

private func report(_ outcome: String, reason: String = "none", on: String = "", summary: String = "Did it.") -> String {
    #"{"outcome":"\#(outcome)","blocked_reason":"\#(reason)","blocked_on":"\#(on)","summary":"\#(summary)"}"#
}

private func turnFailed(_ message: String) -> String {
    #"{"type":"turn.failed","error":{"message":"\#(message)"}}"#
}

private func lines(_ events: [String]) -> Data {
    Data((events.joined(separator: "\n") + "\n").utf8)
}

struct CodexAdapterTests {
    @Test func eachJobFieldAddsItsArguments() {
        let base = ["exec", "--json", "--skip-git-repo-check"]
        let cases: [(String, (inout JobSettings) -> Void, [String])] = [
            ("no field", { _ in }, base + schemaArguments),
            ("model", { $0.model = "gpt-test" }, base + ["-m", "gpt-test"] + schemaArguments),
            ("effort", { $0.effort = "low" }, base + ["-c", "model_reasoning_effort=low"] + schemaArguments),
            ("permission", { $0.permission = "read-only" }, base + ["-s", "read-only"] + schemaArguments),
            ("extra arguments", { $0.extraArgs = ["--add-dir", "/data"] }, base + schemaArguments + ["--add-dir", "/data"]),
        ]
        for (field, change, expected) in cases {
            #expect(codex.invocation(for: job(change), prompt: "Report.", runFolder: folder).arguments == expected, "\(field)")
        }
    }

    @Test func everyFieldTogetherKeepsTheOrderAndEndsWithTheExtraArguments() {
        let settings = job {
            $0.model = "gpt-test"
            $0.effort = "xhigh"
            $0.permission = "workspace-write"
            $0.extraArgs = ["--add-dir", "/data", "two words"]
        }
        #expect(codex.invocation(for: settings, prompt: "Report.", runFolder: folder).arguments == [
            "exec", "--json", "--skip-git-repo-check", "-m", "gpt-test", "-c", "model_reasoning_effort=xhigh", "-s", "workspace-write",
        ] + schemaArguments + ["--add-dir", "/data", "two words"])
    }

    @Test func theInstructionAndHowToReportTheSandboxComeBeforeTheTaskAndTheSchemaIsAFileInTheRunFolder() {
        let invocation = codex.invocation(for: job(), prompt: "Summarize the pull requests.", runFolder: folder)
        let stdin = String(decoding: invocation.stdin, as: UTF8.self)
        let task = "\n\nTask:\nSummarize the pull requests."
        #expect(stdin.hasPrefix(Report.instruction + "\n\n") && stdin.hasSuffix(task))
        let sandbox = stdin.dropFirst(Report.instruction.count).dropLast(task.count)
        #expect(sandbox.contains(#""permission""#) && sandbox.contains(#""Codex sandbox""#), "\(sandbox)")
        #expect(invocation.files == ["report-schema.json": Data(Report.schema.serialized(expandedLevels: 0).utf8)])
    }

    /// The reading rules, in the order they are tried. The first rule that matches decides.
    @Test(arguments: [
        ("no output, with stderr", JugiCore.ExitStatus.code(1), [], "Reading prompt from stdin...\nError: the config file is not valid\n",
         Outcome.failed(exitCode: 1, message: "codex exited with code 1 without a result. stderr.log ends with: Reading prompt from stdin... / Error: the config file is not valid")),
        ("only the thread start, stopped by a signal", .signal(9), [threadStarted], "",
         .failed(exitCode: nil, message: "codex was stopped by signal 9 without a result.")),
        ("only retries", .code(1), [threadStarted, retry, retry], "ERROR: stream disconnected before completion\n",
         .failed(exitCode: 1, message: "codex exited with code 1 without a result. stderr.log ends with: ERROR: stream disconnected before completion")),
        ("a report in an item that is not an agent message", .code(0), [
            threadStarted,
            #"{"type":"item.completed","item":{"type":"reasoning","text":"{\"outcome\":\"completed\",\"blocked_reason\":\"none\",\"blocked_on\":\"\",\"summary\":\"Did it.\"}"}}"#,
        ], "",
         .failed(exitCode: 0, message: "codex exited with code 0 without a result.")),
        ("a failed turn that is not authorized", .code(1), [
            threadStarted,
            #"{"type":"error","message":"Reconnecting... 2/5 (unexpected status 401 Unauthorized: Missing bearer or basic authentication in header)"}"#,
            #"{"type":"item.completed","item":{"type":"error","message":"A warning that does not end the turn."}}"#,
            turnFailed("unexpected status 401 Unauthorized: Missing bearer or basic authentication in header"),
        ], "",
         .blocked(Block(reason: .authentication, on: "Codex", detail: "unexpected status 401 Unauthorized: Missing bearer or basic authentication in header", fix: "Log in with codex login."))),
        ("a failed turn that asks to sign in again", .code(1), [threadStarted, turnFailed("Your access token could not be refreshed. Please log out and sign in again.")], "",
         .blocked(Block(reason: .authentication, on: "Codex", detail: "Your access token could not be refreshed. Please log out and sign in again.", fix: "Log in with codex login."))),
        ("another failed turn", .code(1), [threadStarted, turnFailed("The 'x' model is not supported when using Codex with a ChatGPT account.")], "",
         .failed(exitCode: 1, message: "The 'x' model is not supported when using Codex with a ChatGPT account.")),
        ("a failed turn wins over a completed report", .code(1), [threadStarted, message(report("completed")), turnFailed("stream disconnected before completion")], "",
         .failed(exitCode: 1, message: "stream disconnected before completion")),
        ("a failed turn without a message", .code(1), [threadStarted, message(report("completed")), #"{"type":"turn.failed"}"#],
         "Reading prompt from stdin...\nERROR: the stream ended\n",
         .failed(exitCode: 1, message: "codex exited with code 1 after its turn failed without a message. stderr.log ends with: Reading prompt from stdin... / ERROR: the stream ended")),
        ("a failed turn with an empty message and nothing on stderr", .code(1), [threadStarted, turnFailed("")], "",
         .failed(exitCode: 1, message: "codex exited with code 1 after its turn failed without a message.")),
        ("a blocked report wins over a failed turn after it", .code(1), [
            threadStarted, message(report("blocked", reason: "authentication", on: "GitHub CLI", summary: "Run gh auth login.")), turnFailed("stream disconnected before completion"),
        ], "",
         .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "Run gh auth login."))),
        ("a blocked report wins over a failed login after it", .code(1), [
            threadStarted, message(report("blocked", reason: "permission", on: "Linear MCP", summary: "The tool call was denied.")), turnFailed("unexpected status 401 Unauthorized"),
        ], "",
         .blocked(Block(reason: .permission, on: "Linear MCP", detail: "The tool call was denied."))),
        ("retries, then a completed report", .code(0), [threadStarted, retry, retry, message(report("completed", summary: "Posted the report."))], "",
         .succeeded(summary: "Posted the report.")),
        ("retries that are not authorized, then a completed report", .code(0), [threadStarted, unauthorizedRetry, unauthorizedRetry, message(report("completed", summary: "Posted the report."))], "",
         .succeeded(summary: "Posted the report.")),
        ("a plain message, then the report", .code(0), [threadStarted, message("Listing the pull requests.\n"), message(report("completed", summary: "Posted the report."))], "",
         .succeeded(summary: "Posted the report.")),
        ("a blocked report", .code(0), [threadStarted, message(report("blocked", reason: "permission", on: "  Linear   MCP ", summary: "The tool call was denied."))], "",
         .blocked(Block(reason: .permission, on: "Linear MCP", detail: "The tool call was denied."))),
        ("a block on Codex's sandbox", .code(0), [
            threadStarted, message(report("blocked", reason: "permission", on: "Codex sandbox", summary: "The sandbox has no network, so curl could not resolve example.com.")),
        ], "",
         .blocked(Block(reason: .permission, on: "Codex sandbox", detail: "The sandbox has no network, so curl could not resolve example.com.", fix: sandboxFix))),
        ("a token without a scope is no block on the sandbox", .code(0), [
            threadStarted, message(report("blocked", reason: "permission", on: "GitHub CLI", summary: "The token has no repo scope.")),
        ], "",
         .blocked(Block(reason: .permission, on: "GitHub CLI", detail: "The token has no repo scope."))),
        ("a blocked report on an exit that is not clean", .code(1), [message(report("blocked", reason: "authentication", on: "GitHub CLI", summary: "Run gh auth login."))], "",
         .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "Run gh auth login."))),
        ("no report on a clean exit", .code(0), [threadStarted, message("All done.")], "",
         .succeeded(summary: "All done.")),
        ("no report on an exit that is not clean", .code(2), [threadStarted, message("Half done.")], "",
         .failed(exitCode: 2, message: "codex exited with code 2: Half done.")),
        ("a report that is not one", .code(0), [message(#"{"outcome":"maybe","summary":"?"}"#)], "",
         .succeeded(summary: #"{"outcome":"maybe","summary":"?"}"#)),
    ] as [(String, JugiCore.ExitStatus, [String], String, Outcome)])
    func readingARun(_ rule: String, status: JugiCore.ExitStatus, events: [String], stderr: String, expected: Outcome) {
        #expect(codex.read(status: status, events: lines(events), stderr: Data(stderr.utf8), job: jobID, settings: job()).outcome == expected, "\(rule)")
    }

    @Test func theSessionIsTheFirstThreadEvenForARunThatStoppedEarlyAndNoRunHasACost() {
        let finished = codex.read(status: .code(0), events: lines([threadStarted, message(report("completed"))]), stderr: Data(), job: jobID, settings: job())
        #expect(finished.sessionID == "thread-1")
        #expect(finished.costUSD == nil)
        let twoThreads = lines([threadStarted, #"{"type":"thread.started","thread_id":"thread-2"}"#, message(report("completed"))])
        #expect(codex.read(status: .code(0), events: twoThreads, stderr: Data(), job: jobID, settings: job()).sessionID == "thread-1")
        let stopped = codex.read(status: .signal(15), events: Data("\(threadStarted)\n{\"type\":\"item.comp".utf8), stderr: Data(), job: jobID, settings: job())
        #expect(stopped.sessionID == "thread-1")
        #expect(stopped.costUSD == nil)
    }

    @Test(arguments: [
        (JugiCore.ExitStatus.code(0), "Logged in using ChatGPT\n", LoginState.loggedIn),
        (.code(1), "Not logged in\n", .loggedOut),
        (.code(1), "WARNING: the config file has an unknown key\n  Not logged in\n", .loggedOut),
        (.code(2), "error: unrecognized subcommand 'status'\n\nUsage: codex login [OPTIONS]\n", .unknown),
        (.code(0), "", .unknown),
        (.signal(15), "", .unknown),
    ] as [(JugiCore.ExitStatus, String, LoginState)])
    func readingTheLoginCheck(status: JugiCore.ExitStatus, output: String, expected: LoginState) {
        #expect(codex.readLoginCheck(status: status, output: Data(output.utf8)) == expected)
    }

    @Test func theReadableLogShowsMessagesCommandsFileChangesOtherItemsAndTheResult() {
        let events = [
            threadStarted,
            #"{"type":"turn.started"}"#,
            #"{"type":"item.completed","item":{"type":"reasoning","text":"Planning the summary."}}"#,
            message("Checking the account.\n"),
            #"{"type":"item.started","item":{"type":"command_execution","command":"/bin/zsh -lc 'gh api user'"}}"#,
            #"{"type":"item.completed","item":{"type":"command_execution","command":"/bin/zsh -lc 'gh api user\n  --jq .login'"}}"#,
            retry,
            #"{"type":"item.completed","item":{"type":"error","message":"A warning that does not end the turn."}}"#,
            #"{"type":"item.completed","item":{"type":"todo_list","items":[{"text":"List the pull requests","completed":true}]}}"#,
            #"{"type":"item.completed","item":{"type":"command_execution","command":"echo \#(String(repeating: "x", count: 125))"}}"#,
            #"{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"/work/notes.md","kind":"add"},{"path":"/work/old.md","kind":"delete"}]}}"#,
            #"{"type":"item.completed","item":{"id":"item_7","type":"mcp_tool_call","server":"tracker","tool":"get_issue","arguments":{"url":"https://example.com/issues/1"},"status":"completed"}}"#,
            message(report("blocked", reason: "authentication", on: "GitHub CLI", summary: "Run gh auth login.")),
            #"{"type":"turn.completed"}"#,
        ]
        #expect(codex.readableLog(of: lines(events)) == [
            "Checking the account.",
            "> command: /bin/zsh -lc 'gh api user --jq .login'",
            "> command: echo \(String(repeating: "x", count: 115))...",
            "> file change: add /work/notes.md, delete /work/old.md",
            #"> mcp_tool_call: {"arguments":{"url":"https://example.com/issues/1"},"server":"tracker","tool":"get_issue"}"#,
            "Result: blocked on GitHub CLI (authentication): Run gh auth login.",
        ])
    }

    /// The result line says what the run records.
    @Test(arguments: [
        ("a completed report", [message(report("completed", summary: "Posted the report."))], ["Result: completed: Posted the report."]),
        ("a blocked report on a name with extra spaces", [message(report("blocked", reason: "permission", on: "  Linear   MCP ", summary: "The tool call was denied."))],
         ["Result: blocked on Linear MCP (permission): The tool call was denied."]),
        ("a blocked report without a summary", [message(#"{"outcome":"blocked","blocked_reason":"authentication","blocked_on":"GitHub CLI"}"#)],
         ["Result: blocked on GitHub CLI (authentication): The agent said that it was blocked but did not say why."]),
        ("a block on Codex's sandbox", [message(report("blocked", reason: "permission", on: "Codex sandbox", summary: "The sandbox has no network."))],
         ["Result: blocked on Codex sandbox (permission): The sandbox has no network."]),
        ("a failed turn", [turnFailed("stream disconnected before completion")], ["Result: failed: stream disconnected before completion"]),
        ("a failed login", [turnFailed("Your access token could not be refreshed. Please log out and sign in again.")],
         ["Result: blocked on Codex (authentication): Your access token could not be refreshed. Please log out and sign in again."]),
        ("a failed turn without a message", [#"{"type":"turn.failed"}"#], ["Result: failed: the turn failed without a message."]),
        ("a blocked report, then a failed turn", [
            message(report("blocked", reason: "authentication", on: "GitHub CLI", summary: "Run gh auth login.")), turnFailed("stream disconnected before completion"),
        ], ["Result: blocked on GitHub CLI (authentication): Run gh auth login."]),
    ] as [(String, [String], [String])])
    func theResultLineSaysWhatTheRunRecords(_ rule: String, events: [String], expected: [String]) {
        #expect(codex.readableLog(of: lines(events)) == expected, "\(rule)")
    }

    @Test func jugiOpenResumesTheThreadAndTheLoginCheckAnswersOnStandardError() {
        #expect(codex.resumeArguments(sessionID: "thread-1") == ["resume", "thread-1"])
        #expect(Reopening(session: "thread-1", of: codex, for: job(), terminal: [:]).arguments == ["codex", "resume", "thread-1"])
        #expect(codex.loginCheckArguments == ["login", "status"])
        #expect(codex.loginCheckStream == .error)
    }

    @Test func addAndEditWarnAboutAnEffortOrPermissionCodexDoesNotKnow() throws {
        for effort in ["low", "medium", "high", "xhigh", "max", "ultra"] {
            #expect(codex.warnings(for: job { $0.effort = effort }).isEmpty, "\(effort)")
        }
        for permission in ["read-only", "workspace-write", "danger-full-access"] {
            #expect(codex.warnings(for: job { $0.permission = permission }).isEmpty, "\(permission)")
        }
        let warnings = codex.warnings(for: job { $0.effort = "extreme"; $0.permission = "plan" })
        try #require(warnings.count == 2)
        #expect(warnings[0].contains("'extreme'") && warnings[1].contains("'plan'"))
    }
}
