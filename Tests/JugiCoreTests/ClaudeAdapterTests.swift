import Foundation
@testable import JugiCore
import Testing

private let claude = try! #require(Agent.claude.adapter)
private let jobID = try! JobID("daily-report")
private let claudeLoginFix = "Log in with claude auth login, or run claude and use /login."
private let reportArguments = ["--append-system-prompt", Report.instruction, "--json-schema", Report.schema.serialized(expandedLevels: 0)]
private let folder = URL(fileURLWithPath: "/runs/daily-report/20261208T100000Z-s", isDirectory: true)

private func job(_ change: (inout JobSettings) -> Void = { _ in }) -> JobSettings {
    var settings = JobSettings(name: "Daily report", schedule: .hourly, cwd: "/work")
    change(&settings)
    return settings
}

@Test func eachJobFieldAddsItsArguments() {
    let base = ["-p", "--output-format", "stream-json", "--verbose"]
    // The model and effort come before the report, and the permission mode and extra arguments after it.
    let cases: [(String, (inout JobSettings) -> Void, [String])] = [
        ("no field", { _ in }, base + reportArguments),
        ("model", { $0.model = "haiku" }, base + ["--model", "haiku"] + reportArguments),
        ("effort", { $0.effort = "low" }, base + ["--settings", #"{"env": {"CLAUDE_CODE_EFFORT_LEVEL": "low"}}"#] + reportArguments),
        ("permission", { $0.permission = "plan" }, base + reportArguments + ["--permission-mode", "plan"]),
        ("extra arguments", { $0.extraArgs = ["--max-turns", "3"] }, base + reportArguments + ["--max-turns", "3"]),
    ]
    for (field, change, expected) in cases {
        let invocation = claude.invocation(for: job(change), prompt: "Report.", runFolder: folder)
        #expect(invocation.arguments == expected, "\(field)")
        #expect(invocation.stdin == Data("Report.".utf8))
        #expect(invocation.files.isEmpty)
    }
}

@Test func everyFieldTogetherKeepsTheOrderAndEndsWithTheExtraArguments() {
    let settings = job {
        $0.model = "sonnet"
        $0.effort = #"high", "X": "y"#
        $0.permission = "acceptEdits"
        $0.extraArgs = ["--allowed-tools", "Bash(gh *)", "two words"]
    }
    let arguments = claude.invocation(for: settings, prompt: "Report.", runFolder: folder).arguments
    #expect(arguments == ["-p", "--output-format", "stream-json", "--verbose", "--model", "sonnet",
                          "--settings", #"{"env": {"CLAUDE_CODE_EFFORT_LEVEL": "high\", \"X\": \"y"}}"#]
        + reportArguments + ["--permission-mode", "acceptEdits", "--allowed-tools", "Bash(gh *)", "two words"])
    // An effort with quotes stays one string value inside the settings.
    let settings2 = try? JSONSerialization.jsonObject(with: Data(arguments[7].utf8)) as? [String: [String: String]]
    #expect(settings2?["env"]?["CLAUDE_CODE_EFFORT_LEVEL"] == #"high", "X": "y"#)
}

@Test func theReportSchemaHasExactlyTheFourRequiredStringFields() throws {
    let schema = try #require(try JSONSerialization.jsonObject(with: Data(Report.schema.serialized(expandedLevels: 0).utf8)) as? [String: Any])
    let properties = try #require(schema["properties"] as? [String: [String: Any]])
    #expect(Set(properties.keys) == ["outcome", "blocked_reason", "blocked_on", "summary"])
    #expect(properties.values.allSatisfy { $0["type"] as? String == "string" })
    #expect(properties["outcome"]?["enum"] as? [String] == ["completed", "blocked"])
    #expect(properties["blocked_reason"]?["enum"] as? [String] == ["none", "authentication", "permission", "other"])
    #expect(Set(schema["required"] as? [String] ?? []) == Set(properties.keys))
    #expect(schema["additionalProperties"] as? Bool == false)
}

/// Every adapter reads its report with this rule, so a block that an agent reported is never lost.
@Test func aBlockedReportBlocksWhateverElseItLacks() {
    let unexplained = "The agent said that it was blocked but did not say why."
    #expect(Report(parsing: ["outcome": "blocked"]) == .blocked(reason: .other, on: "unknown", summary: unexplained))
    #expect(Report(parsing: ["outcome": "blocked", "blocked_reason": "permission", "blocked_on": " Linear\nMCP ", "summary": " "])
        == .blocked(reason: .permission, on: "Linear MCP", summary: unexplained))
}

private let initEvent = #"{"type":"system","subtype":"init","session_id":"session-1","mcp_servers":[{"name":"linear","status":"needs-auth"},{"name":"slack","status":"failed"}]}"#

private func result(isError: Bool = false, text: String = "", report: String? = nil, apiErrorStatus: String = "null", terminalReason: String = "completed") -> String {
    #"{"type":"result","is_error":\#(isError),"terminal_reason":"\#(terminalReason)","result":"\#(text)","structured_output":\#(report ?? "null"),"session_id":"session-2","total_cost_usd":0.5,"api_error_status":\#(apiErrorStatus)}"#
}

private func report(_ outcome: String, reason: String = "none", on: String = "", summary: String = "Did it.") -> String {
    #"{"outcome":"\#(outcome)","blocked_reason":"\#(reason)","blocked_on":"\#(on)","summary":"\#(summary)"}"#
}

/// The reading rules, in the order they are tried. The first rule that matches decides.
@Test(arguments: [
    ("no result event", JugiCore.ExitStatus.code(1), [initEvent], "boot\nfatal: no network\n",
     Outcome.failed(exitCode: 1, message: "claude exited with code 1 without a result. stderr.log ends with: boot / fatal: no network")),
    ("no output at all, stopped by a signal", .signal(9), [], "",
     .failed(exitCode: nil, message: "claude was stopped by signal 9 without a result.")),
    ("not logged in", .code(1), [result(isError: true, text: "Not logged in · Please run /login", terminalReason: "api_error")], "",
     .blocked(Block(reason: .authentication, on: "Claude Code", detail: "Not logged in · Please run /login", fix: claudeLoginFix))),
    ("an API status of 401", .code(1), [result(isError: true, text: "Invalid bearer token", apiErrorStatus: "401", terminalReason: "api_error")], "",
     .blocked(Block(reason: .authentication, on: "Claude Code", detail: "Invalid bearer token", fix: claudeLoginFix))),
    ("an API status of 401 without a text", .code(1), [result(isError: true, apiErrorStatus: "401", terminalReason: "api_error")], "",
     .blocked(Block(reason: .authentication, on: "Claude Code", detail: "claude ended because its login failed.", fix: claudeLoginFix))),
    ("another error", .code(1), [initEvent, result(isError: true, text: "Overloaded", apiErrorStatus: "529", terminalReason: "api_error")], "",
     .failed(exitCode: 1, message: "api_error: Overloaded")),
    ("an error wins over a report", .code(0), [result(isError: true, text: "Reached max turns", report: report("completed"), terminalReason: "max_turns")], "",
     .failed(exitCode: 0, message: "max_turns: Reached max turns")),
    ("a blocked report", .code(0), [initEvent, result(report: report("blocked", reason: "permission", on: "Linear MCP", summary: "The tool call was denied."))], "",
     .blocked(Block(reason: .permission, on: "Linear MCP", detail: "The tool call was denied.",
                    fix: "To log in to the MCP server linear, run claude mcp login linear in /work, or run claude there and use /mcp."))),
    ("a blocked report with no reason and no platform", .code(0), [result(report: report("blocked", summary: "Stuck."))], "",
     .blocked(Block(reason: .other, on: "unknown", detail: "Stuck."))),
    ("a blocked report without a summary", .code(0), [result(text: "Text.", report: #"{"outcome":"blocked","blocked_reason":"authentication","blocked_on":"GitHub CLI"}"#)], "",
     .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "The agent said that it was blocked but did not say why."))),
    ("a blocked report with only its outcome, on an exit that is not clean", .code(1), [initEvent, result(report: #"{"outcome":"blocked"}"#)], "",
     .blocked(Block(reason: .other, on: "unknown", detail: "The agent said that it was blocked but did not say why."))),
    ("a blocked report from a run that was stopped", .signal(15), [result(report: report("blocked", reason: "permission", on: "Linear MCP", summary: "Denied."))], "",
     .blocked(Block(reason: .permission, on: "Linear MCP", detail: "Denied."))),
    ("a completed report", .code(0), [initEvent, result(text: "ignored", report: report("completed", summary: "Posted the report."))], "",
     .succeeded(summary: "Posted the report.")),
    ("no report on a clean exit", .code(0), [result(text: "All done.")], "",
     .succeeded(summary: "All done.")),
    ("no report on an exit that is not clean", .code(2), [result(text: "Half done.")], "",
     .failed(exitCode: 2, message: "claude exited with code 2: Half done.")),
    ("a report that is not one", .code(0), [result(text: "Done.", report: #"{"outcome":"maybe","summary":"?"}"#)], "",
     .succeeded(summary: "Done.")),
] as [(String, JugiCore.ExitStatus, [String], String, Outcome)])
func readingARun(_ rule: String, status: JugiCore.ExitStatus, events: [String], stderr: String, expected: Outcome) {
    let reading = claude.read(status: status, events: Data((events.joined(separator: "\n") + "\n").utf8), stderr: Data(stderr.utf8), job: jobID, settings: job())
    #expect(reading.outcome == expected, "\(rule)")
}

@Test func theSessionAndCostComeFromTheResultOrElseTheSessionFromInit() {
    let finished = claude.read(status: .code(0), events: Data("\(initEvent)\n\(result(text: "ok"))\n".utf8), stderr: Data(), job: jobID, settings: job())
    #expect(finished.sessionID == "session-2")
    #expect(finished.costUSD == 0.5)
    // A run stopped before it ended has no result, but its session can still be reopened.
    let stopped = claude.read(status: .signal(15), events: Data("\(initEvent)\n{\"type\":\"assistant\",\"mess".utf8), stderr: Data(), job: jobID, settings: job())
    #expect(stopped.sessionID == "session-1")
    #expect(stopped.costUSD == nil)
}

@Test(arguments: [
    (JugiCore.ExitStatus.code(0), #"{"loggedIn": true, "email": "someone@example.com", "orgName": "Example"}"#, LoginState.loggedIn),
    (.code(1), #"{"loggedIn": false, "authMethod": "none"}"#, .loggedOut),
    (.code(1), "error: unknown command 'auth'", .unknown),
    (.code(0), "", .unknown),
    (.signal(15), "", .unknown),
] as [(JugiCore.ExitStatus, String, LoginState)])
func readingTheLoginCheck(status: JugiCore.ExitStatus, output: String, expected: LoginState) {
    #expect(claude.readLoginCheck(status: status, output: Data(output.utf8)) == expected)
}

@Test func theReadableLogShowsTextToolCallsAndTheResult() {
    let events = [
        initEvent,
        #"{"type":"assistant","message":{"content":[{"type":"text","text":"Checking the account.\n"},{"type":"tool_use","name":"Bash","input":{"command":"gh api user\n  --jq .login","description":"Show the login"}}]}}"#,
        #"{"type":"user","message":{"content":[{"type":"tool_result","content":"gh: To get started with GitHub CLI, please run: gh auth login"}]}}"#,
        #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__linear__get_issue","input":{"id":"ABC-1"}},{"type":"tool_use","name":"StructuredOutput","input":{"outcome":"blocked"}}]}}"#,
        result(report: report("blocked", reason: "authentication", on: "GitHub CLI", summary: "Run gh auth login.")),
    ].joined(separator: "\n")
    #expect(claude.readableLog(of: Data(events.utf8)) == [
        "Checking the account.",
        "> Bash: gh api user --jq .login",
        #"> mcp__linear__get_issue: {"id":"ABC-1"}"#,
        "Result: blocked on GitHub CLI (authentication): Run gh auth login.",
    ])
}

@Test func theResumeCommandAndTheLoginCheckNeedNoModel() {
    #expect(claude.resumeArguments(sessionID: "session-1") == ["--resume", "session-1"])
    #expect(claude.loginCheckArguments == ["auth", "status", "--json"])
}

@Test func addAndEditWarnAboutAnEffortOrPermissionModeTheAgentDoesNotKnow() {
    #expect(claude.warnings(for: job { $0.effort = "low"; $0.permission = "plan" }).isEmpty)
    let warnings = claude.warnings(for: job { $0.effort = "extreme"; $0.permission = "yolo" })
    #expect(warnings.count == 2)
    #expect(warnings[0].contains("'extreme'") && warnings[1].contains("'yolo'"))
}
