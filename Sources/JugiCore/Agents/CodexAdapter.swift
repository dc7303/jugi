import Foundation

/// Codex, run as `codex exec --json` with the prompt on standard input.
struct CodexAdapter: AgentAdapter {
    let executableName = "codex"
    let loginName = "Codex"
    let loginFix = "Log in with codex login."
    let knownEfforts = ["low", "medium", "high", "xhigh", "max", "ultra"]
    let knownPermissions = ["read-only", "workspace-write", "danger-full-access"]
    let rulesName = codexSandboxName
    let loginCheckArguments = ["login", "status"]
    let loginCheckStream = StandardStream.error

    func readLoginCheck(status: ExitStatus, output: Data) -> LoginState {
        for line in String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text == "Not logged in" { return .loggedOut }
            if text.hasPrefix("Logged in") { return .loggedIn }
        }
        return .unknown
    }

    func invocation(for job: JobSettings, prompt: String, runFolder: URL) -> AgentInvocation {
        var arguments = ["exec", "--json", "--skip-git-repo-check"]
        if let model = job.model { arguments += ["-m", model] }
        if let effort = job.effort { arguments += ["-c", "model_reasoning_effort=\(effort)"] }
        if let permission = job.permission { arguments += ["-s", permission] }
        arguments += ["--output-schema", runFolder.appending(component: schemaFile).path]
        // Codex has no option that adds to the system prompt, so the report instruction goes before the task.
        let preamble = [Report.instruction, rulesInstruction(for: job)].compactMap { $0 }.joined(separator: "\n\n")
        let stdin = preamble + "\n\nTask:\n" + prompt
        return AgentInvocation(
            arguments: arguments + job.extraArgs,
            stdin: Data(stdin.utf8),
            files: [schemaFile: Data(Report.schema.serialized(expandedLevels: 0).utf8)]
        )
    }

    func rulesInstruction(for job: JobSettings) -> String? {
        CodexSandbox(job).instruction
    }

    /// Codex's events do not say what the sandbox denied, so the text names each setting that the job lacks.
    func rulesFix(for job: JobID, settings: JobSettings, denied: [String]) -> String? {
        CodexSandbox(settings).fix(for: job, cwd: settings.cwd)
    }

    func refusal(for job: JobSettings) -> String? {
        CodexSandbox(job).refusal
    }

    func read(status: ExitStatus, events: Data, stderr: Data, job: JobID, settings: JobSettings) -> AgentReading {
        let stream = CodexStream(events)
        return AgentReading(
            outcome: outcome(of: stream, status: status, stderr: stderr, job: job, settings: settings), sessionID: stream.threadID,
            tokens: stream.tokens
        )
    }

    /// The first rule that matches decides, so a failed turn after a blocked report does not hide the block.
    private func outcome(of stream: CodexStream, status: ExitStatus, stderr: Data, job: JobID, settings: JobSettings) -> Outcome {
        switch (stream.lastMessage.flatMap(report(in:)), stream.failure, stream.lastMessage) {
        case (.blocked(let reason, let on, let summary)?, _, _):
            return .blocked(reportedBlock(reason, on: on, summary: summary, job: job, settings: settings))
        case (_, let failure?, _) where isLoginFailure(failure):
            return .blocked(loginBlock(detail: failure))
        case (_, ""?, _):
            return .failed(exitCode: status.code, message: "\(exited(status)) after its turn failed without a message." + stderrEnding(stderr))
        case (_, let failure?, _):
            return .failed(exitCode: status.code, message: failure)
        case (_, nil, nil):
            return .failed(exitCode: status.code, message: "\(exited(status)) without a result." + stderrEnding(stderr))
        case (.completed(let summary)?, nil, _):
            return .succeeded(summary: summary)
        case (nil, nil, let message?) where status == .code(0):
            return .succeeded(summary: finalSummary(message))
        case (nil, nil, let message?):
            return .failed(exitCode: status.code, message: "\(exited(status)): \(message)")
        }
    }

    func readableLog(of events: Data) -> [String] {
        var lastReport: Report?
        return jsonLines(events).compactMap { event -> String? in
            switch event["type"] as? String {
            case "item.completed":
                guard let item = event["item"] as? [String: Any] else { return nil }
                if item["type"] as? String == "agent_message" { lastReport = report(in: item["text"] as? String ?? "") }
                return logLine(for: item)
            case "turn.failed":
                if case .blocked? = lastReport { return nil }
                let failure = failureMessage(of: event)
                if isLoginFailure(failure) { return resultLine(loginBlock(detail: failure)) }
                return "Result: failed: " + (failure.isEmpty ? "the turn failed without a message." : failure)
            default:
                return nil
            }
        }
    }

    func resumeArguments(sessionID: String) -> [String] {
        ["resume", sessionID]
    }

    private func logLine(for item: [String: Any]) -> String? {
        guard let type = item["type"] as? String else { return nil }
        switch type {
        case "agent_message":
            let text = item["text"] as? String ?? ""
            return switch report(in: text) {
            case .completed(let summary)?: "Result: completed: \(summary)"
            case .blocked(let reason, let on, let summary)?: resultLine(Block(reason: reason, on: on, detail: summary))
            case nil: text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case "command_execution":
            return "> command: \(oneLine(item["command"] as? String ?? "", limit: 120))"
        case "file_change":
            let changes = (item["changes"] as? [[String: Any]] ?? []).map { "\($0["kind"] as? String ?? "") \($0["path"] as? String ?? "")" }
            return "> file change: \(oneLine(changes.joined(separator: ", "), limit: 120))"
        case "reasoning", "todo_list", "error":
            return nil
        default:
            let fields = item.filter { !["id", "type", "status"].contains($0.key) }
            let json = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes]))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
            return "> \(type): \(oneLine(json, limit: 120))"
        }
    }

    private func exited(_ status: ExitStatus) -> String {
        switch status {
        case .code(let code): "\(executableName) exited with code \(code)"
        case .signal(let signal): "\(executableName) was stopped by signal \(signal)"
        }
    }
}

private let schemaFile = "report-schema.json"

private let loginFailures = ["401 Unauthorized", "sign in again"]

/// The parts of a `codex exec --json` run that jugi reads. An `error` event is a retry that may still recover,
/// so only a failed turn is final.
private struct CodexStream {
    var threadID: String?
    var lastMessage: String?
    var failure: String?
    /// The usage of the last `turn.completed`, which counts every turn of the thread so far. A failed turn has none.
    var tokens: TokenUsage?

    init(_ events: Data) {
        for event in jsonLines(events) {
            switch event["type"] as? String {
            case "thread.started":
                threadID = threadID ?? (event["thread_id"] as? String)
            case "item.completed":
                let item = event["item"] as? [String: Any]
                if item?["type"] as? String == "agent_message", let text = item?["text"] as? String { lastMessage = text }
            case "turn.completed":
                tokens = codexTokens(event["usage"])
            case "turn.failed":
                failure = failureMessage(of: event)
            default:
                continue
            }
        }
    }
}

/// Codex counts the tokens that it read from its cache and wrote to it inside `input_tokens`, and the reasoning tokens
/// inside `output_tokens`. An older Codex, such as 0.100, wrote neither `cache_write_input_tokens` nor
/// `reasoning_output_tokens`.
private func codexTokens(_ usage: Any?) -> TokenUsage? {
    let keys = ["input_tokens", "cached_input_tokens", "cache_write_input_tokens", "output_tokens", "reasoning_output_tokens"]
    guard let counts = tokenCounts(in: usage, keys), let input = counts["input_tokens"], let output = counts["output_tokens"] else { return nil }
    let cacheRead = counts["cached_input_tokens"] ?? 0
    let cacheWrite = counts["cache_write_input_tokens"] ?? 0
    let unread = input - min(input, cacheRead)
    return reported(TokenUsage(
        input: unread - min(unread, cacheWrite), cacheRead: cacheRead, cacheWrite: cacheWrite, output: output,
        reasoning: counts["reasoning_output_tokens"]
    ))
}

private func failureMessage(of event: [String: Any]) -> String {
    (event["error"] as? [String: Any])?["message"] as? String ?? ""
}

private func isLoginFailure(_ failure: String) -> Bool {
    loginFailures.contains { failure.contains($0) }
}

private func report(in message: String) -> Report? {
    Report(parsing: try? JSONSerialization.jsonObject(with: Data(message.utf8)))
}

private func resultLine(_ block: Block) -> String {
    "Result: blocked on \(block.on) (\(block.reason.rawValue)): \(block.detail)"
}

private func stderrEnding(_ stderr: Data) -> String {
    let tail = lastLines(of: stderr)
    return tail.isEmpty ? "" : " stderr.log ends with: \(tail)"
}
