import ArgumentParser
import Foundation
import JugiCore

/// The options `add` and `edit` share. Each one changes its field only when it is given.
struct JobOptions: ParsableArguments {
    @Option(help: "Name to show for the job. add uses the id when this is not given or is empty.")
    var name: String?

    @Option(help: "Agent that runs the job: claude or codex. add uses claude when neither this nor --command is given.")
    var agent: String?

    @Option(help: "Model for the agent. An empty value clears it.")
    var model: String?

    @Option(help: "Effort level for the agent. An empty value clears it.")
    var effort: String?

    @Option(help: ArgumentHelp("Cron schedule in local time: minute, hour, day of month, month, day of week.", valueName: "expression"))
    var cron: String?

    @Option(help: ArgumentHelp("Run every day at this local time.", valueName: "HH:MM"))
    var daily: String?

    @Option(help: ArgumentHelp("Run Monday to Friday at this local time.", valueName: "HH:MM"))
    var weekdays: String?

    @Flag(help: "Run at the start of every hour.")
    var hourly = false

    @Option(help: ArgumentHelp("Folder the job runs in. add uses the current folder when this is not given.", valueName: "path"))
    var cwd: String?

    @Option(help: ArgumentHelp("Prompt for the agent.", valueName: "text"))
    var prompt: String?

    @Option(help: ArgumentHelp("File that holds the prompt. Use - to read standard input.", valueName: "path"))
    var promptFile: String?

    @Option(help: ArgumentHelp(
        "Shell command that the job runs instead of an agent. /bin/sh runs it in the job's folder with the environment of your login shell. In edit, this replaces the command of a command job.",
        valueName: "text"
    ))
    var command: String?

    @Option(help: ArgumentHelp("Environment variable for each run. Repeat it to set more.", valueName: "KEY=VALUE"))
    var env: [String] = []

    @Option(help: """
        Permission mode for the agent. Claude Code gets it as --permission-mode: acceptEdits, auto, bypassPermissions, \
        manual, dontAsk, or plan. Codex gets it as --sandbox, the sandbox of the shell commands it runs: read-only, \
        workspace-write, or danger-full-access. In workspace-write, Codex writes in the job's folder but not in its \
        .git folder, and has the network when its setting sandbox_workspace_write.network_access is true. Codex's own \
        configuration file can set that, and so can -c in the extra arguments, such as with --add-extra-arg=-c \
        --add-extra-arg=sandbox_workspace_write.network_access=true. An empty value clears it.
        """)
    var permission: String?

    @Option(help: ArgumentHelp("Shell command that must succeed before the agent or the command starts. An empty value clears it.", valueName: "command"))
    var precheck: String?

    @Option(help: ArgumentHelp("Stop a run after this many minutes.", valueName: "minutes"))
    var timeoutMinutes: Int?

    @Option(help: ArgumentHelp("Start a missed fire time when it is at most this many minutes late.", valueName: "minutes"))
    var catchUpMinutes: Int?

    @Option(help: ArgumentHelp("Keep run records for this many days.", valueName: "days"))
    var historyDays: Int?

    @Option(help: ArgumentHelp("Keep the logs of runs for this many days. Their records stay for --history-days.", valueName: "days"))
    var logDays: Int?

    @Option(
        parsing: .unconditionalSingleValue,
        help: ArgumentHelp("Extra argument for the agent. Repeat it to pass more. In edit, these replace the old list.", valueName: "argument")
    )
    var extraArg: [String] = []

    @Option(
        parsing: .unconditionalSingleValue,
        help: ArgumentHelp(
            "Extra argument to add at the end of the job's list. Repeat it to add more. Unlike --extra-arg, it keeps the arguments the job has.",
            valueName: "argument"
        )
    )
    var addExtraArg: [String] = []

    var givesNothing: Bool {
        name == nil && agent == nil && model == nil && effort == nil && cron == nil && daily == nil && weekdays == nil
            && !hourly && cwd == nil && prompt == nil && promptFile == nil && command == nil && env.isEmpty && permission == nil
            && precheck == nil && timeoutMinutes == nil && catchUpMinutes == nil && historyDays == nil && logDays == nil
            && extraArg.isEmpty && addExtraArg.isEmpty
    }

    /// For add: a command job runs no agent, so `--command` takes no prompt and no option of an agent.
    func checkCommandJob() throws {
        guard command != nil else { return }
        let refused = promptOptions + agentOptions
        guard refused.isEmpty else {
            throw CommandError("--command makes a command job, which runs no agent, so it takes no \(orList(refused)).")
        }
    }

    /// For edit: a job keeps its kind. A command job takes no prompt and no option of an agent, and an agent job takes
    /// no command. `editOptions` are the options of an agent that only edit has, such as --clear-extra-args, if given.
    func checkKind(of id: JobID, running agent: Agent, editOptions: [String]) throws {
        guard agent == .command else {
            guard command == nil else {
                throw CommandError("\(id) runs \(agent.rawValue), and a job keeps its kind, so it takes no --command. To run a command, remove it with jugi rm \(id) and add it again with jugi add --command.")
            }
            return
        }
        guard promptOptions.isEmpty else {
            throw CommandError("\(id) runs a command, which has no prompt. Change the command with --command.")
        }
        let refused = agentOptions + editOptions
        guard refused.isEmpty else {
            throw CommandError("\(id) runs a command and no agent, so it takes no \(orList(refused)).")
        }
    }

    private var promptOptions: [String] {
        [("--prompt", prompt != nil), ("--prompt-file", promptFile != nil)].filter { $0.1 }.map { $0.0 }
    }

    private var agentOptions: [String] {
        [
            ("--agent", agent != nil), ("--model", model != nil), ("--effort", effort != nil), ("--permission", permission != nil),
            ("--extra-arg", !extraArg.isEmpty), ("--add-extra-arg", !addExtraArg.isEmpty),
        ].filter { $0.1 }.map { $0.0 }
    }

    func schedule() throws -> CronSchedule? {
        guard [cron != nil, daily != nil, weekdays != nil, hourly].filter({ $0 }).count <= 1 else {
            throw CommandError("Give only one of --cron, --daily, --weekdays, and --hourly.")
        }
        if let cron {
            do {
                return try CronSchedule(cron)
            } catch let error as CronError where error.field == nil {
                throw CommandError("\(error) Or use --daily HH:MM, --weekdays HH:MM, or --hourly.")
            }
        }
        if let daily { return try .daily(at: TimeOfDay(parsing: daily)) }
        if let weekdays { return try .weekdays(at: TimeOfDay(parsing: weekdays)) }
        return hourly ? .hourly : nil
    }

    func promptText() throws -> String? {
        guard prompt == nil || promptFile == nil else { throw CommandError("Give only one of --prompt and --prompt-file.") }
        if let prompt { return prompt }
        guard let promptFile else { return nil }
        if promptFile == "-" { return readStandardInput() }
        guard let data = FileManager.default.contents(atPath: promptFile), let text = String(data: data, encoding: .utf8) else {
            throw CommandError("Cannot read the prompt file \(promptFile). Check that it exists and holds UTF-8 text.")
        }
        return text
    }

    func apply(to settings: inout JobSettings, currentDirectory: URL) throws {
        if let name { settings.name = name }
        if let schedule = try schedule() { settings.schedule = schedule }
        if let agent {
            let parsed = try Agent(parsing: agent)
            guard parsed != .command else {
                throw CommandError("--agent takes \(orList(Agent.agents.map(\.rawValue))). To run a shell command instead of an agent, give it with --command.")
            }
            settings.agent = parsed
        }
        if command != nil { settings.agent = .command }
        if let model { settings.model = model }
        if let effort { settings.effort = effort }
        if let cwd { settings.cwd = JobSettings.workingFolder(cwd, relativeTo: currentDirectory) }
        for assignment in env {
            guard let equals = assignment.firstIndex(of: "=") else {
                throw CommandError("--env needs KEY=VALUE, but got '\(assignment)'.")
            }
            settings.env[String(assignment[..<equals])] = String(assignment[assignment.index(after: equals)...])
        }
        if let permission { settings.permission = permission }
        if let precheck { settings.precheck = precheck }
        if let timeoutMinutes { settings.timeoutMinutes = timeoutMinutes }
        if let catchUpMinutes { settings.catchUpMinutes = catchUpMinutes }
        if let historyDays { settings.historyDays = historyDays }
        if let logDays { settings.logDays = logDays }
        if !extraArg.isEmpty { settings.extraArgs = extraArg }
        settings.extraArgs += addExtraArg
        if let refusal = settings.agent.adapter?.refusal(for: settings) { throw CommandError(refusal) }
    }
}

func readStandardInput() -> String {
    String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
}

/// "a", "a or b", or "a, b, or c".
private func orList(_ items: [String]) -> String {
    guard items.count > 2 else { return items.joined(separator: " or ") }
    return items.dropLast().joined(separator: ", ") + ", or " + items[items.count - 1]
}
