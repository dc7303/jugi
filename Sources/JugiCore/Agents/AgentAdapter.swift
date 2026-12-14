import Foundation

/// Everything jugi knows about one agent's command line, so the runner and the commands never mention an agent by
/// name. Every member is a pure function of its inputs, but for `rulesFix` and the blocks of `read`, which look at the
/// folders that the job names, as the agent's sandbox does.
public protocol AgentAdapter: Sendable {
    /// The executable jugi looks for on the run environment's `PATH`, such as `claude`.
    var executableName: String { get }
    /// The agent's name, used as the `on` of a block on the agent's own login, such as `Claude Code`. The block's
    /// reason says that it is a login.
    var loginName: String { get }
    /// Tells a person how to log in again.
    var loginFix: String { get }
    var knownEfforts: [String] { get }
    var knownPermissions: [String] { get }

    /// The `on` of a block that the agent's own permission rules caused, such as `Codex sandbox`.
    var rulesName: String { get }
    /// What the agent is told about its permission rules before the task, or nil when it is told nothing.
    func rulesInstruction(for job: JobSettings) -> String?
    /// The job settings that allow what the rules denied, or nil when jugi does not know them. `denied` holds the calls
    /// that the run's events say were denied, as rules in the agent's own syntax.
    func rulesFix(for job: JobID, settings: JobSettings, denied: [String]) -> String?
    /// Why the agent would refuse to start with the job's settings, or nil. jugi add and jugi edit refuse such a job.
    func refusal(for job: JobSettings) -> String?

    /// Arguments of the login check. It must not call a model.
    var loginCheckArguments: [String] { get }
    /// The stream that carries the login check's answer. jugi keeps that one in memory and throws the other away.
    var loginCheckStream: StandardStream { get }
    /// `output` is what the login check printed on `loginCheckStream`.
    func readLoginCheck(status: ExitStatus, output: Data) -> LoginState

    /// `runFolder` is where the runner writes `files` before it starts the agent.
    func invocation(for job: JobSettings, prompt: String, runFolder: URL) -> AgentInvocation
    /// `job` and `settings` are the run's job, so that what a block says can name the job and the settings it has.
    func read(status: ExitStatus, events: Data, stderr: Data, job: JobID, settings: JobSettings) -> AgentReading
    /// The readable view of `events.jsonl`: the agent's text, one line per tool call, and the final result.
    func readableLog(of events: Data) -> [String]
    func resumeArguments(sessionID: String) -> [String]
}

public enum ExitStatus: Equatable, Sendable {
    case code(Int32)
    case signal(Int32)

    public var code: Int32? {
        if case .code(let code) = self { code } else { nil }
    }
}

public enum StandardStream: Sendable {
    case output, error
}

public enum LoginState: Equatable, Sendable {
    case loggedIn
    case loggedOut
    /// The check gave no answer, so it does not block the run.
    case unknown
}

public struct AgentInvocation: Equatable, Sendable {
    public var arguments: [String]
    public var stdin: Data
    /// Files to write into the run folder, by name.
    public var files: [String: Data]

    public init(arguments: [String], stdin: Data, files: [String: Data] = [:]) {
        self.arguments = arguments
        self.stdin = stdin
        self.files = files
    }
}

public struct AgentReading: Equatable, Sendable {
    public var outcome: Outcome
    public var sessionID: String?
    public var costUSD: Double?
    public var tokens: TokenUsage?

    public init(outcome: Outcome, sessionID: String? = nil, costUSD: Double? = nil, tokens: TokenUsage? = nil) {
        self.outcome = outcome
        self.sessionID = sessionID
        self.costUSD = costUSD
        self.tokens = tokens
    }
}

private let adapters: [Agent: any AgentAdapter] = [
    .claude: ClaudeAdapter(),
    .codex: CodexAdapter(),
]

extension Agent {
    /// nil for `.command`, which runs a shell command and no agent.
    public var adapter: (any AgentAdapter)? { adapters[self] }
}

extension AgentAdapter {
    /// Warnings for an effort or permission this adapter does not know. Such a value is still saved and passed on.
    public func warnings(for settings: JobSettings) -> [String] {
        let checks: [(field: String, value: String?, known: [String])] = [
            ("effort", settings.effort, knownEfforts),
            ("permission mode", settings.permission, knownPermissions),
        ]
        return checks.compactMap { check in
            guard let value = check.value, !check.known.contains(value) else { return nil }
            return "\(executableName) does not know the \(check.field) '\(value)'. It knows \(check.known.joined(separator: ", ")). The job keeps '\(value)' and passes it on."
        }
    }
}

extension AgentAdapter {
    /// A block on the agent's own login, before the run or during it. It tells the person how to log in again.
    public func loginBlock(detail: String) -> Block {
        Block(reason: .authentication, on: loginName, detail: detail, fix: loginFix)
    }

    /// The summary of a run that ended with exit code 0 and a last message that is not a report. An empty message
    /// would print as "Succeeded in 0m 3s: .", so it becomes a sentence that says that there was none.
    func finalSummary(_ message: String) -> String {
        plainText(message).allSatisfy(\.isWhitespace) ? "\(executableName) ended without a final message." : message
    }

    /// The one rule that adds a fix to a block that the agent reported: a permission block on the agent's own rules
    /// gets the settings that allow what they denied, and any other block, such as a token without a scope, gets none.
    /// A name counts when it starts with `rulesName` in any case, because an agent adds words after a name, such as
    /// "codex sandbox (network)", and the start still leaves "PayPal sandbox" out.
    func reportedBlock(_ reason: BlockReason, on: String, summary: String, job: JobID, settings: JobSettings, denied: [String] = []) -> Block {
        guard reason == .permission, on.lowercased().hasPrefix(rulesName.lowercased()) else {
            return Block(reason: reason, on: on, detail: summary)
        }
        return Block(reason: reason, on: on, detail: summary, fix: rulesFix(for: job, settings: settings, denied: denied))
    }
}

/// Lines that are not a JSON object are skipped, so a partly written last line does not hide the rest.
func jsonLines(_ data: Data) -> [[String: Any]] {
    data.split(separator: UInt8(ascii: "\n")).compactMap { line in
        try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
    }
}

func tokenCounts(in usage: Any?, _ keys: [String]) -> [String: Int]? {
    guard let fields = usage as? [String: Any] else { return nil }
    var counts: [String: Int] = [:]
    for key in keys {
        guard let value = fields[key] else { continue }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), let count = number as? Int, count >= 0 else {
            return nil
        }
        counts[key] = count
    }
    return counts
}

/// `usage`, or nil when it counts no token. Every model call reads and writes tokens, so a usage of zeros means that no
/// count reached the agent's output, as when no token count reached `codex exec` before its turn completed.
func reported(_ usage: TokenUsage) -> TokenUsage? {
    usage.total > 0 ? usage : nil
}

/// A block's `on` is shown in one line of the menu bar and of `jugi list`, so a long name is cut.
func platformName(_ text: String) -> String {
    let name = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return name.isEmpty ? Block.unknownPlatform : String(name.prefix(80))
}

/// The last lines of a process's output that are not empty, joined into one line. A line of nothing but escape
/// sequences counts as empty.
func lastLines(of data: Data, count: Int = 3) -> String {
    plainText(String(decoding: data, as: UTF8.self))
        .split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
        .suffix(count)
        .joined(separator: " / ")
}

/// `shellQuoted(argument)` for a command that a block names. nil when the argument holds a character that `plainText`
/// removes or replaces, because jugi prints a block's text plain, and a pasted command would then pass another argument.
func shellWord(_ argument: String) -> String? {
    plainText(argument).unicodeScalars.elementsEqual(argument.unicodeScalars) ? shellQuoted(argument) : nil
}

/// `jugi edit` options that add `arguments` to the end of a job's extra arguments, or nil when jugi cannot print one.
func addingExtraArgs(_ arguments: [String]) -> String? {
    jugiOptions("--add-extra-arg", arguments)
}

/// `jugi edit` options that replace a job's extra arguments with `arguments`, or nil when jugi cannot print one.
func replacingExtraArgs(_ arguments: [String]) -> String? {
    jugiOptions("--extra-arg", arguments)
}

/// The sentence that stands for a command that jugi does not print, because `value` holds a character that it does
/// not print.
func notPrinted(_ value: String) -> String {
    "jugi prints no command for this, because \(value) holds a character that it does not print."
}

/// An option of jugi with each of `values`. A value follows `=`, so that one that starts with `-` stays a value. jugi's
/// parser takes `--option=` as the option alone and the next word as its value, and finds no `=` that a mark such as a
/// combining accent joins into one character, so an empty value and one that starts with such a mark are words of
/// their own.
private func jugiOptions(_ option: String, _ values: [String]) -> String? {
    var words: [String] = []
    for value in values {
        guard let word = shellWord(value) else { return nil }
        words.append(value.isEmpty || ("=" + value).first != "=" ? "\(option) \(word)" : "\(option)=\(word)")
    }
    return words.joined(separator: " ")
}

func oneLine(_ text: String, limit: Int) -> String {
    let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return flat.count > limit ? String(flat.prefix(limit)) + "..." : flat
}
