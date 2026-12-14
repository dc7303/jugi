import Foundation

/// Claude Code, run as `claude -p --output-format stream-json --verbose` with the prompt on standard input.
struct ClaudeAdapter: AgentAdapter {
    let executableName = "claude"
    let loginName = "Claude Code"
    let loginFix = "Log in with claude auth login, or run claude and use /login."
    let knownEfforts = ["low", "medium", "high", "xhigh", "max"]
    let knownPermissions = ["acceptEdits", "auto", "bypassPermissions", "manual", "dontAsk", "plan"]
    let rulesName = "Claude Code permissions"
    let loginCheckArguments = ["auth", "status", "--json"]
    let loginCheckStream = StandardStream.output

    /// The output holds the account's email and organization, so only `loggedIn` is read.
    func readLoginCheck(status: ExitStatus, output: Data) -> LoginState {
        let fields = try? JSONSerialization.jsonObject(with: output) as? [String: Any]
        return switch fields?["loggedIn"] as? Bool {
        case true?: .loggedIn
        case false?: .loggedOut
        case nil: .unknown
        }
    }

    func invocation(for job: JobSettings, prompt: String, runFolder: URL) -> AgentInvocation {
        var arguments = ["-p", "--output-format", "stream-json", "--verbose"]
        if let model = job.model { arguments += ["--model", model] }
        // --effort is ignored when the user's settings pin this variable, and --settings overrides it.
        if let effort = job.effort {
            let settings = JSONValue.object([("env", .object([("CLAUDE_CODE_EFFORT_LEVEL", .string(effort))]))])
            arguments += ["--settings", settings.serialized(expandedLevels: 0)]
        }
        arguments += ["--append-system-prompt", Report.instruction, "--json-schema", Report.schema.serialized(expandedLevels: 0)]
        if let permission = job.permission { arguments += ["--permission-mode", permission] }
        return AgentInvocation(arguments: arguments + job.extraArgs, stdin: Data(prompt.utf8))
    }

    /// The stream says which calls Claude Code denied, so the agent is told nothing more than the report instruction.
    func rulesInstruction(for job: JobSettings) -> String? {
        nil
    }

    /// `--allowedTools` with the rule of each denied call, unless the job already has the rule.
    func rulesFix(for job: JobID, settings: JobSettings, denied: [String]) -> String? {
        rulesFix(for: job, settings: settings, denied: denied, afterLogin: false)
    }

    /// After a login's sentence, "it" would read as the server, so the rule's sentence names the denied calls.
    private func rulesFix(for job: JobID, settings: JobSettings, denied: [String], afterLogin: Bool) -> String? {
        guard !denied.isEmpty else { return nil }
        let allowed = allowedRules(in: settings.extraArgs)
        let missing = denied.filter { !allowed.contains($0) }
        guard !missing.isEmpty else {
            return "The job already allows \(listed(denied)) with --allowedTools, so something outside the job's settings denied the call, such as a deny rule in Claude Code's settings."
        }
        let subject = afterLogin ? (missing.count == 1 ? "the denied call" : "the denied calls") : "it"
        guard let options = addingExtraArgs(["--allowedTools"] + missing) else {
            let rules = missing.count == 1 ? "the rule of the denied call" : "the rules of the denied calls"
            let form = "A shell command's rule is Bash(<command>) with its exact command, and another tool's rule is the tool's name."
            return "To allow \(subject), add --allowedTools and \(rules) to the job's extra arguments with jugi edit \(job) --add-extra-arg. \(form) \(notPrinted(missing.count == 1 ? "the rule" : "a rule"))"
        }
        return "To allow \(subject), run jugi edit \(job) \(options)."
    }

    func refusal(for job: JobSettings) -> String? {
        nil
    }

    func read(status: ExitStatus, events: Data, stderr: Data, job: JobID, settings: JobSettings) -> AgentReading {
        let stream = ClaudeStream(events)
        return AgentReading(
            outcome: outcome(of: stream, status: status, stderr: stderr, job: job, settings: settings),
            sessionID: stream.result?.sessionID ?? stream.sessionID,
            costUSD: stream.result?.costUSD,
            tokens: stream.result?.tokens
        )
    }

    /// The first rule that matches decides.
    private func outcome(of stream: ClaudeStream, status: ExitStatus, stderr: Data, job: JobID, settings: JobSettings) -> Outcome {
        guard let result = stream.result else {
            let tail = lastLines(of: stderr)
            return .failed(exitCode: status.code, message: "\(exited(status)) without a result." + (tail.isEmpty ? "" : " stderr.log ends with: \(tail)"))
        }
        if result.isError, loginFailures.contains(where: { $0.matches(result) }) {
            return .blocked(loginBlock(detail: result.text.isEmpty ? "\(executableName) ended because its login failed." : result.text))
        }
        if result.isError {
            return .failed(exitCode: status.code, message: "\(result.terminalReason ?? "error"): \(result.text)")
        }
        switch Report(parsing: result.report) {
        case .blocked(let reason, let on, let summary)?:
            // A server that needs a login offers the agent no tools to call, so a block that names one needs its login.
            let servers = mcpServers(stream.serversNeedingLogin, namedBy: on, programs: stream.lastPrograms)
            let login = servers.isEmpty ? nil : mcpLoginFix(servers, cwd: settings.cwd)
            // The stream says that Claude Code's rules denied the calls that stopped the agent, which is firmer than the
            // name the agent gave, and a login would not let those calls run, so such a block gets both fixes.
            if reason == .permission, let denied = stream.stoppingDenials {
                let rules = rulesFix(for: job, settings: settings, denied: denied, afterLogin: login != nil)
                let fixes = [login, rules].compactMap { $0.map(sentence) }
                return .blocked(Block(reason: .permission, on: rulesName, detail: summary, fix: fixes.isEmpty ? nil : fixes.joined(separator: " ")))
            }
            if let login {
                return .blocked(Block(reason: reason, on: on, detail: summary, fix: login))
            }
            return .blocked(reportedBlock(reason, on: on, summary: summary, job: job, settings: settings))
        case .completed(let summary)?:
            return .succeeded(summary: summary)
        case nil where status == .code(0):
            return .succeeded(summary: finalSummary(result.text))
        case nil:
            return .failed(exitCode: status.code, message: "\(exited(status)): \(result.text)")
        }
    }

    func readableLog(of events: Data) -> [String] {
        var lines: [String] = []
        for event in jsonLines(events) {
            switch event["type"] as? String {
            case "assistant":
                let content = (event["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                for block in content {
                    if block["type"] as? String == "text", let text = block["text"] as? String {
                        lines.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    } else if block["type"] as? String == "tool_use", let name = block["name"] as? String, name != reportTool {
                        lines.append("> \(name): \(toolSummary(block["input"]))")
                    }
                }
            case "result":
                let result = ClaudeResult(event)
                let line = switch (result.isError, Report(parsing: result.report)) {
                case (true, _): "Result: \(result.terminalReason ?? "error"): \(result.text)"
                case (false, .completed(let summary)?): "Result: completed: \(summary)"
                case (false, .blocked(let reason, let on, let summary)?): "Result: blocked on \(on) (\(reason.rawValue)): \(summary)"
                case (false, nil): "Result: \(result.text)"
                }
                lines.append(line)
            default:
                continue
            }
        }
        return lines
    }

    func resumeArguments(sessionID: String) -> [String] {
        ["--resume", sessionID]
    }

    private func exited(_ status: ExitStatus) -> String {
        switch status {
        case .code(let code): "\(executableName) exited with code \(code)"
        case .signal(let signal): "\(executableName) was stopped by signal \(signal)"
        }
    }
}

/// Claude's tool that carries the report. Its call is the report, which the result line already shows.
private let reportTool = "StructuredOutput"

private enum LoginFailure {
    case resultText(containing: String)
    case apiErrorStatus(Int)

    func matches(_ result: ClaudeResult) -> Bool {
        switch self {
        case .resultText(let text): result.text.contains(text)
        case .apiErrorStatus(let status): result.apiErrorStatus == status
        }
    }
}

private let loginFailures: [LoginFailure] = [
    .resultText(containing: "Not logged in"),
    .apiErrorStatus(401),
]

/// The result's `modelUsage` counts, per model, every call that `total_cost_usd` prices, those of subagents and of
/// compaction among them, while its `usage` counts the main loop's alone. Claude Code counts the input tokens read from
/// its cache and written to it apart from `inputTokens`, and the thinking tokens inside `outputTokens`. A Claude Code
/// that does not count thinking writes no `thinkingTokens`.
private func claudeTokens(_ modelUsage: Any?) -> TokenUsage? {
    guard let models = modelUsage as? [String: Any] else { return nil }
    let keys = ["inputTokens", "cacheReadInputTokens", "cacheCreationInputTokens", "outputTokens", "thinkingTokens"]
    let perModel = models.values.compactMap { entry -> TokenUsage? in
        guard let counts = tokenCounts(in: entry, keys), let input = counts["inputTokens"], let cacheRead = counts["cacheReadInputTokens"],
              let cacheWrite = counts["cacheCreationInputTokens"], let output = counts["outputTokens"] else { return nil }
        return TokenUsage(input: input, cacheRead: cacheRead, cacheWrite: cacheWrite, output: output, reasoning: counts["thinkingTokens"])
    }
    guard let first = perModel.first, perModel.count == models.count else { return nil }
    return reported(perModel.dropFirst().reduce(first, +))
}

/// The parts of a stream-json run that jugi reads.
private struct ClaudeStream {
    var sessionID: String?
    var serversNeedingLogin: [String] = []
    var result: ClaudeResult?
    /// The rules that allow the calls that Claude Code's rules denied in the agent's last turn, nil when those denials
    /// are not what stopped the agent. See `init`.
    var stoppingDenials: [String]?
    /// The programs of the shell commands of the agent's last turn, each by the last part of its path.
    var lastPrograms: [String] = []

    /// The agent stops at a failure that it cannot get past, and reports it, so the calls of its last turn before the
    /// report are what the report is about. A turn is one assistant message, which Claude Code writes as one event per
    /// call with the message's id. A call was denied when a `permission_denied` event or the result's
    /// `permission_denials` names its id. The denials stopped the agent when a call of that turn was denied and no
    /// other call of it failed for another reason. The agent sends the calls of a turn together, often a call and a
    /// check of what it made, so a call that failed and names a word that a denied call names, such as the file that
    /// the denied call would have made, failed because of the denial. See `NamedWords` for the spellings of a word that
    /// count. Any other failure of that turn leaves it open which failure the report is about. Only the calls of the
    /// last turn are read, since a long session holds many.
    init(_ events: Data) {
        var sawInit = false
        var calls: [(turn: String, id: String, tool: String, input: Any?)] = []
        var denied: Set<String> = []
        var failed: Set<String> = []
        for (index, event) in jsonLines(events).enumerated() {
            switch (event["type"] as? String, event["subtype"] as? String) {
            case ("system", "init") where !sawInit:
                sawInit = true
                sessionID = event["session_id"] as? String
                let servers = event["mcp_servers"] as? [[String: Any]] ?? []
                serversNeedingLogin = servers.filter { $0["status"] as? String == "needs-auth" }.compactMap { $0["name"] as? String }
            case ("assistant", _):
                let message = event["message"] as? [String: Any]
                let turn = message?["id"] as? String ?? "event \(index)"
                for block in message?["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
                    guard let id = block["id"] as? String, let tool = block["name"] as? String, tool != reportTool else { continue }
                    calls.append((turn, id, tool, block["input"]))
                }
            case ("system", "permission_denied"):
                if let id = event["tool_use_id"] as? String { denied.insert(id) }
            case ("user", _):
                let content = (event["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                for block in content where block["type"] as? String == "tool_result" && block["is_error"] as? Bool == true {
                    if let id = block["tool_use_id"] as? String { failed.insert(id) }
                }
            case ("result", _):
                let result = ClaudeResult(event)
                self.result = result
                denied.formUnion(result.deniedCalls)
            default:
                continue
            }
        }
        let lastTurn = calls.filter { $0.turn == calls.last?.turn }.map {
            (id: $0.id, rule: allowingRule(tool: $0.tool, input: $0.input), words: NamedWords(tool: $0.tool, input: $0.input))
        }
        lastPrograms = lastTurn.flatMap(\.words.programs)
        let deniedCalls = lastTurn.filter { denied.contains($0.id) }
        let deniedWords = deniedCalls.reduce(into: Set<String>()) { $0.formUnion($1.words.words) }
        let otherFailure = lastTurn.contains { failed.contains($0.id) && !denied.contains($0.id) && !$0.words.nameAny(of: deniedWords) }
        guard !deniedCalls.isEmpty, !otherFailure else { return }
        stoppingDenials = deniedCalls.compactMap(\.rule).reduce(into: []) { rules, rule in
            if !rules.contains(rule) { rules.append(rule) }
        }
    }
}

/// The words that a call names besides its programs and options: the words of a shell command after the program of
/// each of its commands, or the path or address of another tool, each path also by its last part. A check of a file
/// may spell its name another way: a word with `*`, `?`, or `[` is a pattern of the shell, which names each word that
/// it matches, and a word that a grep command looks for names each word that holds it when grep reads names: when it
/// is given no file and the command before it in a pipe is `ls` or `find`, which print the names of files. Each value
/// of `-e` is a word that grep looks for, and without one, its first word after the options is. Other commands, such
/// as `cat` or `git log`, print what files hold, which the word may be part of. The programs that bash runs for the
/// command, which `shellPrograms` finds, are kept apart.
private struct NamedWords {
    var words: Set<String> = []
    var patterns: Set<String> = []
    var sought: Set<String> = []
    var programs: [String] = []

    init(tool: String, input: Any?) {
        let fields = input as? [String: Any] ?? [:]
        if tool == "Bash", let command = fields["command"] as? String {
            var previous: String?
            for simple in command.split(whereSeparator: { ";&|\n".contains($0) }) {
                let parts = simple.split(whereSeparator: { $0.isWhitespace || "()<>'\"`".contains($0) })
                let program = parts.first.map { Self.lastPart(String($0)) }
                words.formUnion(Self.named(parts.dropFirst().filter { !$0.hasPrefix("-") }))
                // `|` before the command, but not the `||` of "or"; `|&` pipes standard error too.
                let before = command[..<simple.startIndex].suffix(2)
                let readsPipe = (before.hasSuffix("|") && !before.hasSuffix("||")) || before.hasSuffix("|&")
                if readsPipe, let program, ["grep", "egrep", "fgrep", "rg"].contains(program), let previous, ["ls", "find"].contains(previous) {
                    sought.formUnion(Self.sought(by: parts.dropFirst()))
                }
                previous = program
            }
            programs = shellPrograms(command)
        } else {
            words.formUnion(Self.named(["file_path", "path", "notebook_path", "url"].compactMap { (fields[$0] as? String).map { Substring($0) } }))
        }
        patterns = words.filter { $0.contains { "*?[".contains($0) } }
    }

    /// Whether these words name one of `others`.
    func nameAny(of others: Set<String>) -> Bool {
        !words.isDisjoint(with: others) || others.contains { other in
            patterns.contains { fnmatch($0, other, 0) == 0 } || sought.contains { other.contains($0) }
        }
    }

    /// The words that a grep looks for in what it reads: each value of `-e`, or else its first word after the options.
    /// A grep that is also given a file reads the file and not the pipe, so it looks for none there.
    private static func sought(by arguments: some Sequence<Substring>) -> [String] {
        var patterns: [String] = []
        var others: [String] = []
        var taking = false
        for part in arguments.map(String.init) {
            if taking {
                patterns.append(part)
                taking = false
            } else if part == "-e" || part == "--regexp" {
                taking = true
            } else if part.hasPrefix("--regexp=") {
                patterns.append(String(part.dropFirst("--regexp=".count)))
            } else if !part.hasPrefix("-") {
                others.append(part)
            }
        }
        if patterns.isEmpty, !others.isEmpty { patterns.append(others.removeFirst()) }
        let files = others
        return files.isEmpty ? patterns.filter(namesSomething) : []
    }

    /// The words, each also by its last part as a path, that have a letter or a digit.
    private static func named(_ words: some Sequence<Substring>) -> [String] {
        let words = words.map(String.init)
        return (words + words.map(lastPart)).filter(namesSomething)
    }

    /// A word without a letter or a digit, such as `.` or the `*` of `tests/*`, names nothing.
    private static func namesSomething(_ word: String) -> Bool {
        word.contains { $0.isLetter || $0.isNumber }
    }

    private static func lastPart(_ path: String) -> String { (path as NSString).lastPathComponent }
}

private struct ClaudeResult {
    let isError: Bool
    let terminalReason: String?
    let text: String
    let report: Any?
    let sessionID: String?
    let costUSD: Double?
    let tokens: TokenUsage?
    let apiErrorStatus: Int?
    /// The ids of the calls that Claude Code's permission rules denied.
    let deniedCalls: [String]

    init(_ event: [String: Any]) {
        isError = event["is_error"] as? Bool ?? false
        terminalReason = event["terminal_reason"] as? String
        text = event["result"] as? String ?? ""
        report = event["structured_output"]
        sessionID = event["session_id"] as? String
        costUSD = event["total_cost_usd"] as? Double
        tokens = claudeTokens(event["modelUsage"])
        apiErrorStatus = event["api_error_status"] as? Int
        deniedCalls = (event["permission_denials"] as? [[String: Any]] ?? []).compactMap { $0["tool_use_id"] as? String }
    }
}

/// The rule that allows a call: the exact command for Bash, and the tool's name for any other tool. A command of more
/// than one line gets none, because a rule is one line.
private func allowingRule(tool: String, input: Any?) -> String? {
    guard !tool.isEmpty else { return nil }
    guard tool == "Bash" else { return tool }
    guard let command = (input as? [String: Any])?["command"] as? String, !command.isEmpty, !command.contains(where: \.isNewline) else { return nil }
    return "Bash(\(command))"
}

/// The servers among `servers` that a block on `on` names, in their order. `programs` are the programs of the
/// commands that the agent ran in its last turn, each by the last part of its path.
///
/// The words of a platform outside its notes name a server when, apart from words that every name may have, they are
/// all words of the server's name, or the server's words are all among them: "Linear MCP" and "Linear needs a login"
/// name `plugin:linear:linear`, and "GitLab" does not name `github`. A note does not change which server those words
/// name, so "Linear (token expired)" names it too, except when the note says that the agent reached the platform
/// another way, with a word such as CLI or API or with a URL, or names the program of a command that the agent ran in
/// its last turn, as "GitHub (git push)" does after git push. Then the platform names no server, and when its own words
/// say so, as in "gh CLI (GitHub)", nothing in its note does either. A list in a note names each item as a platform
/// of its own.
func mcpServers(_ servers: [String], namedBy on: String, programs: [String] = []) -> [String] {
    // A program whose words every name may have, such as `claude`, counts as none.
    let ran = Set(programs).map { Set(nameWords($0)).subtracting(genericWords) }.filter { !$0.isEmpty }
    let serverWords = servers.map { Set(nameWords($0)).subtracting(genericWords) }
    func elsewhere(_ words: Set<String>) -> Bool {
        !words.isDisjoint(with: otherWays) || ran.contains { $0.isSubset(of: words) }
    }
    func named(by platform: Platform) -> Set<Int> {
        guard !elsewhere(Set(platform.words)) else { return [] }
        var found: Set<Int> = []
        let own = Set(platform.words).subtracting(genericWords)
        if !own.isEmpty, !elsewhere(Set(platform.notes.joined().flatMap(\.allWords))) {
            found = Set(serverWords.indices.filter { !serverWords[$0].isEmpty && (own.isSubset(of: serverWords[$0]) || serverWords[$0].isSubset(of: own)) })
        }
        for note in platform.notes where note.count > 1 {
            for item in note { found.formUnion(named(by: item)) }
        }
        return found
    }
    let found = platforms(in: on).reduce(into: Set<Int>()) { $0.formUnion(named(by: $1)) }
    return servers.indices.filter(found.contains).map { servers[$0] }
}

/// Words that every platform's name may have. "s" is the end of a possessive, as in "Linear's".
private let genericWords: Set = [
    "plugin", "claude", "ai", "mcp", "server", "servers", "connector", "connectors", "tool", "tools", "the", "integration",
    "workspace", "account", "s",
]

/// Words that say that the agent reached a platform another way than an MCP server.
private let otherWays: Set = ["cli", "clis", "api", "apis", "sdk", "sdks", "webhook", "webhooks", "url", "urls"]

/// A platform that a block names: its own words, and its notes in parentheses, each a list of platforms.
private struct Platform {
    var words: [String] = []
    var notes: [[Platform]] = []

    var allWords: [String] { words + notes.joined().flatMap(\.allWords) }
}

/// The platforms that `text` names. Platforms are split at `,`, `/`, `&`, `+`, `;`, and the word "and". A note in
/// parentheses belongs to the platform before it, and a note still open at the end of the text ends there. The name of
/// a server's tool names the server, and a URL is the word "url".
private func platforms(in text: String) -> [Platform] {
    // Claude Code calls a server's tool mcp__<server>__<tool>, with `_` for each character of the server's name that is
    // not a letter, a digit, `_`, or `-`.
    let text = text
        .replacing(/mcp__([A-Za-z0-9_-]+?)__[A-Za-z0-9_-]+/) { String($0.output.1) }
        .replacing(/[A-Za-z][A-Za-z0-9+.-]*:\/\/[^\s()]*/) { _ in " url " }
    // The platforms of the text, then the list of each note that is still open, innermost last.
    var lists: [[Platform]] = [[Platform()]]
    var word = ""
    func last(_ change: (inout Platform) -> Void) {
        change(&lists[lists.count - 1][lists[lists.count - 1].count - 1])
    }
    func endWord() {
        if word == "and" {
            lists[lists.count - 1].append(Platform())
        } else if !word.isEmpty {
            last { $0.words.append(word) }
        }
        word = ""
    }
    func endNote() {
        let note = lists.removeLast()
        last { $0.notes.append(note) }
    }
    for character in text.lowercased() {
        if character.isLetter || character.isNumber {
            word.append(character)
            continue
        }
        endWord()
        if ",/&+;".contains(character) {
            lists[lists.count - 1].append(Platform())
        } else if character == "(" {
            lists.append([Platform()])
        } else if character == ")", lists.count > 1 {
            endNote()
        }
    }
    endWord()
    while lists.count > 1 { endNote() }
    return lists[0]
}

/// The words of a name in lower case: its runs of letters and digits.
private func nameWords(_ text: String) -> [String] {
    text.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
}

/// How to log in to MCP servers. A server of a project's .mcp.json is known only in that folder, so the text names it.
/// /mcp needs no name, so it stands alone when jugi cannot print a name.
private func mcpLoginFix(_ servers: [String], cwd: String) -> String {
    let nouns = servers.count == 1 ? "the MCP server" : "the MCP servers"
    let commands = servers.compactMap { shellWord($0).map { "claude mcp login \($0)" } }
    guard commands.count == servers.count else {
        return "To log in to \(nouns) \(listed(servers)), run claude in \(cwd) and use /mcp."
    }
    return "To log in to \(nouns) \(listed(servers)), run \(listed(commands)) in \(cwd), or run claude there and use /mcp."
}

/// The values that follow `--allowedTools` or `--allowed-tools` in a job's extra arguments.
private func allowedRules(in arguments: [String]) -> Set<String> {
    var rules: Set<String> = []
    var taking = false
    for argument in arguments {
        if let value = ["--allowedTools=", "--allowed-tools="].lazy.compactMap({ argument.hasPrefix($0) ? String(argument.dropFirst($0.count)) : nil }).first {
            rules.insert(value)
            taking = true
        } else if argument == "--allowedTools" || argument == "--allowed-tools" {
            taking = true
        } else if argument.hasPrefix("-") {
            taking = false
        } else if taking {
            rules.insert(argument)
        }
    }
    return rules
}

private func toolSummary(_ input: Any?) -> String {
    let fields = input as? [String: Any] ?? [:]
    let named = ["command", "file_path", "path", "pattern", "url", "query", "description"].lazy.compactMap { fields[$0] as? String }.first
    let text = named ?? (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    return oneLine(text, limit: 120)
}
