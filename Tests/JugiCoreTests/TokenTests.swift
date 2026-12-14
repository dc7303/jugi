import Foundation
@testable import JugiCore
import Testing

private let jobID = try! JobID("daily-report")
private let settings = JobSettings(name: "Daily report", schedule: .hourly, cwd: "/work")

private func lines(_ events: [String]) -> Data {
    Data((events.joined(separator: "\n") + "\n").utf8)
}

private func read(_ agent: Agent, status: JugiCore.ExitStatus = .code(0), _ events: [String]) -> AgentReading {
    agent.adapter!.read(status: status, events: lines(events), stderr: Data(), job: jobID, settings: settings)
}

private func claudeResult(modelUsage: String?) -> String {
    let report = #"{"outcome":"completed","blocked_reason":"none","blocked_on":"","summary":"Did it."}"#
    let mainLoop = #"{"input_tokens":9,"cache_creation_input_tokens":3212,"cache_read_input_tokens":14523,"output_tokens":41}"#
    return #"{"type":"result","is_error":false,"terminal_reason":"completed","result":"","structured_output":\#(report),"session_id":"session-1","total_cost_usd":0.0123,"usage":\#(mainLoop)"#
        + (modelUsage.map { #","modelUsage":\#($0)"# } ?? "") + "}"
}

private func modelEntry(input: Int, cacheRead: Int, cacheWrite: Int, output: Int, thinking: Int?) -> String {
    #"{"inputTokens":\#(input),"outputTokens":\#(output),"#
        + (thinking.map { #""thinkingTokens":\#($0),"# } ?? "")
        + #""cacheReadInputTokens":\#(cacheRead),"cacheCreationInputTokens":\#(cacheWrite),"webSearchRequests":0,"costUSD":0.006,"contextWindow":200000,"maxOutputTokens":32000}"#
}

private let twoModels = #"{"main-model":\#(modelEntry(input: 9, cacheRead: 14523, cacheWrite: 3212, output: 41, thinking: 12)),"#
    + #""helper-model":\#(modelEntry(input: 120, cacheRead: 5000, cacheWrite: 2000, output: 800, thinking: 350))}"#

private let threadStarted = #"{"type":"thread.started","thread_id":"thread-1"}"#
private let completedReport = #"{"type":"item.completed","item":{"type":"agent_message","text":"{\"outcome\":\"completed\",\"blocked_reason\":\"none\",\"blocked_on\":\"\",\"summary\":\"Did it.\"}"}}"#

private func turnCompleted(_ usage: String) -> String {
    #"{"type":"turn.completed","usage":\#(usage)}"#
}

struct ClaudeTokenTests {
    @Test func aRunsTokensAreThoseOfEveryModelItCalled() {
        let reading = read(.claude, [claudeResult(modelUsage: twoModels)])
        #expect(reading.tokens == TokenUsage(input: 129, cacheRead: 19523, cacheWrite: 5212, output: 841, reasoning: 362))
        #expect(reading.tokens?.total == 25705)
    }

    @Test func aModelWithoutAThinkingCountLeavesTheReasoningUnknown() {
        let entries = #"{"main-model":\#(modelEntry(input: 9, cacheRead: 14523, cacheWrite: 3212, output: 41, thinking: 12)),"#
            + #""helper-model":\#(modelEntry(input: 120, cacheRead: 5000, cacheWrite: 2000, output: 800, thinking: nil))}"#
        #expect(read(.claude, [claudeResult(modelUsage: entries)]).tokens
            == TokenUsage(input: 129, cacheRead: 19523, cacheWrite: 5212, output: 841, reasoning: nil))
    }

    @Test func aSecondResultHoldsTheWholeRun() {
        let first = #"{"main-model":\#(modelEntry(input: 9, cacheRead: 14523, cacheWrite: 3212, output: 41, thinking: 12))}"#
        let reading = read(.claude, [claudeResult(modelUsage: first), claudeResult(modelUsage: twoModels)])
        #expect(reading.tokens == TokenUsage(input: 129, cacheRead: 19523, cacheWrite: 5212, output: 841, reasoning: 362))
    }

    @Test(arguments: [
        ("a run that stopped before its result", [#"{"type":"system","subtype":"init","session_id":"session-1"}"#]),
        ("a result with the main loop's usage alone", [claudeResult(modelUsage: nil)]),
        ("a result that called no model", [claudeResult(modelUsage: "{}")]),
        ("a model without an output count", [claudeResult(modelUsage: #"{"main-model":{"inputTokens":12,"cacheReadInputTokens":0,"cacheCreationInputTokens":0}}"#)]),
        ("a count that is not a whole number", [claudeResult(modelUsage: #"{"main-model":\#(modelEntry(input: 1, cacheRead: 0, cacheWrite: 0, output: 5, thinking: 0).replacingOccurrences(of: #""inputTokens":1"#, with: #""inputTokens":1.5"#))}"#)]),
        ("a count below zero", [claudeResult(modelUsage: #"{"main-model":\#(modelEntry(input: 12, cacheRead: -1, cacheWrite: 0, output: 5, thinking: 0))}"#)]),
        ("a count that is text", [claudeResult(modelUsage: #"{"main-model":\#(modelEntry(input: 12, cacheRead: 0, cacheWrite: 0, output: 5, thinking: 0).replacingOccurrences(of: #""inputTokens":12"#, with: #""inputTokens":"12""#))}"#)]),
        ("a count that is true", [claudeResult(modelUsage: #"{"main-model":\#(modelEntry(input: 12, cacheRead: 0, cacheWrite: 0, output: 5, thinking: 0).replacingOccurrences(of: #""inputTokens":12"#, with: #""inputTokens":true"#))}"#)]),
        ("one model of two without usable counts", [claudeResult(modelUsage: twoModels.replacingOccurrences(of: #""inputTokens":120"#, with: #""inputTokens":-120"#))]),
        ("models whose counts are all zero", [claudeResult(modelUsage: #"{"main-model":\#(modelEntry(input: 0, cacheRead: 0, cacheWrite: 0, output: 0, thinking: 0)),"helper-model":\#(modelEntry(input: 0, cacheRead: 0, cacheWrite: 0, output: 0, thinking: nil))}"#)]),
    ])
    func aRunWithoutUsableUsageHasNoTokens(_ name: String, events: [String]) {
        #expect(read(.claude, events).tokens == nil, "\(name)")
    }
}

struct CodexTokenTests {
    @Test func aRunsTokensAreTheUsageOfItsCompletedTurn() {
        let usage = #"{"input_tokens":24763,"cached_input_tokens":24000,"cache_write_input_tokens":448,"output_tokens":122,"reasoning_output_tokens":64}"#
        let reading = read(.codex, [threadStarted, completedReport, turnCompleted(usage)])
        #expect(reading.tokens == TokenUsage(input: 315, cacheRead: 24000, cacheWrite: 448, output: 122, reasoning: 64))
        #expect(reading.tokens?.total == 24885)
    }

    @Test func aSecondCompletedTurnHoldsTheWholeRun() {
        let first = #"{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":50,"reasoning_output_tokens":20}"#
        let both = #"{"input_tokens":2600,"cached_input_tokens":2000,"cache_write_input_tokens":100,"output_tokens":130,"reasoning_output_tokens":60}"#
        let reading = read(.codex, [threadStarted, turnCompleted(first), completedReport, turnCompleted(both)])
        #expect(reading.tokens == TokenUsage(input: 500, cacheRead: 2000, cacheWrite: 100, output: 130, reasoning: 60))
    }

    @Test func aMissingCacheWriteCountIsZero() {
        let usage = #"{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":50,"reasoning_output_tokens":20}"#
        #expect(read(.codex, [threadStarted, completedReport, turnCompleted(usage)]).tokens
            == TokenUsage(input: 200, cacheRead: 800, cacheWrite: 0, output: 50, reasoning: 20))
    }

    @Test(arguments: [(cacheRead: 150, cacheWrite: 0), (cacheRead: 60, cacheWrite: 60)])
    func cacheCountsAboveTheInputLeaveNoInput(cacheRead: Int, cacheWrite: Int) {
        let usage = #"{"input_tokens":100,"cached_input_tokens":\#(cacheRead),"cache_write_input_tokens":\#(cacheWrite),"output_tokens":5,"reasoning_output_tokens":0}"#
        #expect(read(.codex, [threadStarted, completedReport, turnCompleted(usage)]).tokens
            == TokenUsage(input: 0, cacheRead: cacheRead, cacheWrite: cacheWrite, output: 5, reasoning: 0))
    }

    @Test(arguments: [
        ("a run that stopped before its turn completed", [threadStarted, completedReport]),
        ("a failed turn, which reports no usage", [threadStarted, #"{"type":"turn.failed","error":{"message":"stream disconnected"}}"#]),
        ("a completed turn without usage", [threadStarted, completedReport, #"{"type":"turn.completed"}"#]),
        ("a count below zero", [threadStarted, completedReport, turnCompleted(#"{"input_tokens":-1,"cached_input_tokens":0,"output_tokens":5}"#)]),
        ("the zeros that codex exec writes when no token count reached it", [threadStarted, completedReport, turnCompleted(#"{"input_tokens":0,"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0}"#)]),
    ])
    func aRunWithoutUsableUsageHasNoTokens(_ name: String, events: [String]) {
        #expect(read(.codex, events).tokens == nil, "\(name)")
    }
}

struct TokenFileTests {
    private let run = Run(
        id: RunID("20261208T010000Z-s")!, jobID: jobID, trigger: .scheduled(for: utc("2026-12-08T01:00:00Z")),
        startedAt: utc("2026-12-08T01:00:04Z"),
        ending: .init(at: utc("2026-12-08T01:03:10Z"), outcome: .succeeded(summary: "Posted the report.")),
        agent: .codex, sessionID: "thread-1",
        tokens: TokenUsage(input: 315, cacheRead: 24000, cacheWrite: 448, output: 122, reasoning: 64)
    )

    @Test func theTokensAreWrittenAfterTheCostAndReadBack() throws {
        let text = run.json.serialized(expandedLevels: 1)
        #expect(text.hasSuffix("""
              "costUSD": null,
              "tokens": {"input": 315, "cacheRead": 24000, "cacheWrite": 448, "output": 122, "reasoning": 64}
            }
            """))
        #expect(try JSONDecoder().decode(Run.self, from: Data(text.utf8)) == run)
        var claude = run
        claude.tokens?.reasoning = nil
        #expect(claude.json.serialized(expandedLevels: 1).contains(#""reasoning": null}"#))
        #expect(try JSONDecoder().decode(Run.self, from: Data(claude.json.serialized(expandedLevels: 1).utf8)) == claude)
    }

    @Test func aRunWithoutTokensWritesNull() throws {
        var none = run
        none.tokens = nil
        let text = none.json.serialized(expandedLevels: 1)
        #expect(text.hasSuffix("  \"tokens\": null\n}"))
        #expect(try JSONDecoder().decode(Run.self, from: Data(text.utf8)) == none)
    }

    @Test func aRunFileWrittenBeforeTokensReadsAsNone() throws {
        var older = run
        older.tokens = nil
        let text = older.json.serialized(expandedLevels: 1).replacingOccurrences(of: ",\n  \"tokens\": null", with: "")
        #expect(!text.contains("tokens"))
        #expect(try JSONDecoder().decode(Run.self, from: Data(text.utf8)) == older)
    }

    @Test(arguments: [
        (#""input": 315"#, #""input": -1"#, "'tokens.input': The number is out of range. Use a whole number from 0 to \(Int.max)."),
        (#""output": 122"#, #""output": 99999999999999999999"#, "'tokens.output': The number is out of range. Use a whole number from 0 to \(Int.max)."),
        (#""cacheRead": 24000"#, #""cacheRead": 1.5"#, "'tokens.cacheRead' should be a whole number."),
        (#""reasoning": 64"#, #""reasoning": -2"#, "'tokens.reasoning': The number is out of range. Use a whole number from 0 to \(Int.max)."),
        (#""cacheWrite": 448, "#, "", "The key 'tokens.cacheWrite' is missing."),
    ])
    func aCountThatIsNotOneIsNamedWithWhatItShouldBe(old: String, new: String, problem: String) throws {
        try withTemporaryFolder { folder in
            let store = Store(home: folder)
            _ = try store.addJob(jobID, settings: JobSettings(name: "Daily report", schedule: .hourly, cwd: folder.path), prompt: "Report.", now: utc("2026-12-08T00:00:00Z"), calendar: utcCalendar)
            #expect(try store.claimRun(run.id, of: jobID) == .claimed)
            try store.saveRun(run)
            let file = store.runFile(run.id, of: jobID)
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(text.contains(old))
            try write(text.replacingOccurrences(of: old, with: new), to: file)
            let error = #expect(throws: JugiError.self) { try store.loadRun(run.id, of: jobID) }
            guard case .invalidFile(_, let found) = error else {
                Issue.record("expected an invalid file, got \(String(describing: error))")
                return
            }
            #expect(found == problem)
        }
    }

    @Test func aSumPastTheLargestCountStaysAtIt() {
        let huge = TokenUsage(input: .max, cacheRead: 1, cacheWrite: 0, output: 1, reasoning: .max)
        #expect(huge.total == .max)
        #expect((huge + huge) == TokenUsage(input: .max, cacheRead: 2, cacheWrite: 0, output: 2, reasoning: .max))
    }

    @Test func theReasoningOfASumIsKnownOnlyWhenEveryPartCountedIt() {
        let counted = TokenUsage(input: 1, cacheRead: 2, cacheWrite: 3, output: 4, reasoning: 5)
        let uncounted = TokenUsage(input: 10, cacheRead: 20, cacheWrite: 30, output: 40)
        #expect(counted + counted == TokenUsage(input: 2, cacheRead: 4, cacheWrite: 6, output: 8, reasoning: 10))
        #expect(counted + uncounted == TokenUsage(input: 11, cacheRead: 22, cacheWrite: 33, output: 44, reasoning: nil))
        #expect(uncounted + counted == TokenUsage(input: 11, cacheRead: 22, cacheWrite: 33, output: 44, reasoning: nil))
    }
}

struct TokenRunnerTests {
    @Test func aClaudeRunRecordsTheTokensOfItsResult() throws {
        try withTemporaryFolder { folder in
            let fixture = try RunFixture(in: folder, agent: Fake.prints(Fake.initEvent, claudeResult(modelUsage: twoModels)))
            let report = try fixture.runner().run(fixture.id, trigger: .manual)
            #expect(try fixture.outcome(of: report) == .succeeded(summary: "Did it."))
            guard case .recorded(let run) = report else { return }
            #expect(run.tokens == TokenUsage(input: 129, cacheRead: 19523, cacheWrite: 5212, output: 841, reasoning: 362))
            #expect(run.costUSD == 0.0123)
            #expect(try fixture.store.loadRun(run.id, of: fixture.id) == run)
        }
    }

    @Test func aRunWhoseAgentNeverStartedHasNoTokens() throws {
        try withTemporaryFolder { folder in
            let fixture = try RunFixture(in: folder, login: Fake.loggedOut, agent: Fake.prints(claudeResult(modelUsage: twoModels)))
            let report = try fixture.runner().run(fixture.id, trigger: .manual)
            guard case .recorded(let run) = report else {
                Issue.record("expected a recorded run, got \(report)")
                return
            }
            #expect(!fixture.agentStarted)
            #expect(run.tokens == nil)
            #expect(try fixture.store.loadRun(run.id, of: fixture.id)?.tokens == nil)
        }
    }

    @Test func aCodexRunRecordsTheTokensOfItsLastCompletedTurn() throws {
        try withTemporaryFolder { folder in
            let fixture = try RunFixture(in: folder) { $0.agent = .codex }
            let usage = #"{"input_tokens":24763,"cached_input_tokens":24000,"cache_write_input_tokens":448,"output_tokens":122,"reasoning_output_tokens":64}"#
            try executable(shell: """
                if [ "$1" = login ]; then echo 'Logged in using ChatGPT' >&2; exit 0; fi
                /bin/cat > /dev/null
                \(Fake.prints(threadStarted, completedReport, turnCompleted(usage)))
                """, at: fixture.bin.appending(component: "codex"))
            let report = try fixture.runner().run(fixture.id, trigger: .manual)
            #expect(try fixture.outcome(of: report) == .succeeded(summary: "Did it."))
            guard case .recorded(let run) = report else { return }
            #expect(run.tokens == TokenUsage(input: 315, cacheRead: 24000, cacheWrite: 448, output: 122, reasoning: 64))
            #expect(run.costUSD == nil)
        }
    }
}
