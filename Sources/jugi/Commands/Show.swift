import ArgumentParser
import JugiCore

struct Show: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show a job, its prompt or command, its status, and its five newest runs.",
        discussion: "In --json, prompt holds the job's prompt.md, which is the command of a command job."
    )

    @Argument(help: "Id of the job.")
    var id: String

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        let context = Context.current()
        let store = context.store
        let id = try JobID(id)
        let job = try store.loadJob(id)
        var problems: [String] = []
        func note(_ error: any Error) {
            if !problems.contains("\(error)") { problems.append("\(error)") }
        }
        func read<T>(_ value: () throws -> T) -> T? {
            do { return try value() } catch { note(error); return nil }
        }
        let prompt = read { try store.loadPrompt(id) }
        let status = read { try store.status(of: job, now: context.now, calendar: context.calendar) }
        let runs = read { try newestRuns(store, of: id, limit: 5) } ?? []
        for case .failure(let error) in runs.map(\.record) { note(error) }

        if json {
            printJSON(job, prompt, status, runs)
        } else {
            printText(job, prompt, status, runs, context)
        }
        for problem in problems { printError(problem) }
        if !problems.isEmpty { throw ExitCode.failure }
    }

    private func printJSON(_ job: Job, _ prompt: String?, _ status: JobStatus?, _ runs: [RunRecord]) {
        let document = JSONValue.object([
            ("job", job.json), ("prompt", .optional(prompt)), ("status", status?.json ?? .null), ("runs", runsJSON(runs)),
        ])
        print(document.serialized(expandedLevels: 2))
    }

    private func printText(_ job: Job, _ prompt: String?, _ status: JobStatus?, _ runs: [RunRecord], _ context: Context) {
        let settings = job.settings
        let runsAgent = settings.agent != .command
        print("\(job.id): \(settings.name)")
        print(status.map { statusSentence($0, of: job, context) } ?? "Status unknown, because a file needed to work it out cannot be read.")
        print()
        var fields = [["Schedule", settings.schedule.expression], ["Agent", settings.agent.rawValue]]
        if runsAgent {
            fields.append(["Model", settings.model ?? "(agent default)"])
            fields.append(["Effort", settings.effort ?? "(agent default)"])
        }
        fields.append(["Folder", settings.cwd])
        fields.append(["Environment", settings.env.isEmpty ? "(none)" : settings.env.keys.sorted().joined(separator: ", ")])
        if runsAgent {
            fields.append(["Permission", settings.permission ?? "(agent default)"])
            fields.append(["Extra args", settings.extraArgs.isEmpty ? "(none)" : shellCommand(settings.extraArgs)])
        }
        fields += [
            ["Precheck", settings.precheck ?? "(none)"],
            ["Timeout", "\(settings.timeoutMinutes) minutes"],
            ["Catch-up", "\(settings.catchUpMinutes) minutes"],
            ["History", "\(settings.historyDays) days"],
            ["Logs", "\(settings.logDays) days"],
            ["Armed at", localTime(job.armedAt, context.calendar)],
        ]
        print(table(fields))
        print()
        print(runsAgent ? "Prompt:" : "Command:")
        print((prompt ?? "(cannot be read)").split(separator: "\n", omittingEmptySubsequences: false).map { "  \($0)" }.joined(separator: "\n"))
        print()
        guard !runs.isEmpty else {
            print("No runs yet.")
            return
        }
        print("Newest runs:")
        let (rows, note) = runRows(runs, of: job.id, status: status, context)
        print(table(rows.map { row in
            var row = row
            row[0] = "  " + row[0]
            return row
        }))
        if let note { print(note) }
    }

    private func statusSentence(_ status: JobStatus, of job: Job, _ context: Context) -> String {
        let id = job.id
        let resume = "Run jugi resume \(id) to turn it back on."
        func lastRun(_ last: LastRun?) -> String { last.map { " Last run \($0.runID) \(shortText($0.outcome))." } ?? "" }
        return switch status {
        case .running(let run):
            "Running since \(localTime(run.startedAt, context.calendar)) in run \(run.id)."
        case .paused(let last):
            "Paused. \(resume)" + lastRun(last)
        case .needsAttention(let runID, let block, _):
            "Needs attention: run \(runID) was \(blockText(block)): \(detailAndFix(block, then: "run jugi run \(id)"))"
                + (job.enabled ? "" : " It is paused. \(resume)")
        case .idle(let last, let nextFire):
            "Idle. Next run: \(nextFire.map { localTime($0, context.calendar) } ?? "never")." + lastRun(last)
        }
    }
}
