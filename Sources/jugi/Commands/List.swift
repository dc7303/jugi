import ArgumentParser
import JugiCore

struct List: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List the jobs with their status, next run, and last run.")

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        let context = Context.current()
        var rows: [(job: Job, status: JobStatus)] = []
        var problems: [String] = []
        for id in try context.store.jobIDs() {
            do {
                let job = try context.store.loadJob(id)
                rows.append((job, try context.store.status(of: job, now: context.now, calendar: context.calendar)))
            } catch {
                problems.append("\(error)")
            }
        }

        if json {
            print(JSONValue.array(rows.map { entry($0.job, $0.status) }).serialized(expandedLevels: 2))
        } else if rows.isEmpty && problems.isEmpty {
            print("No jobs yet. Add one with jugi add <id> --daily 09:00 --prompt <text>.")
        } else if !rows.isEmpty {
            let lines = rows.map { line($0.job, $0.status, context) }
            print(table([["ID", "STATUS", "NEXT RUN", "LAST RUN", "AGENT"]] + lines.map(\.cells)))
            if lines.contains(where: \.cut) { print("A cell that ends in … is cut short. Run jugi show <id> to read it in full.") }
        }
        for problem in problems { printError(problem) }
        if !problems.isEmpty { throw ExitCode.failure }
    }

    private func entry(_ job: Job, _ status: JobStatus) -> JSONValue {
        .object([
            ("id", .string(job.id.rawValue)),
            ("name", .string(job.settings.name)),
            ("agent", .string(job.settings.agent.rawValue)),
            ("model", .optional(job.settings.model)),
            ("schedule", .string(job.settings.schedule.expression)),
            ("enabled", .bool(job.enabled)),
            ("status", status.json),
        ])
    }

    /// The row of a job, and whether a cell of it was cut. jugi show prints the agent, the model, and the last run whole.
    private func line(_ job: Job, _ status: JobStatus, _ context: Context) -> (cells: [String], cut: Bool) {
        let agent = cell(job.settings.model.map { "\(job.settings.agent.rawValue) (\($0))" } ?? job.settings.agent.rawValue, width: CellWidth.agent)
        let (next, last): (String, String) = switch status {
        case .running(let run): ("-", "started \(localTime(run.startedAt, context.calendar))")
        case .paused(let last): ("-", last.map { shortText($0.outcome) } ?? "-")
        case .needsAttention(_, let block, _): ("-", blockText(block))
        case .idle(let last, let nextFire): (nextFire.map { localTime($0, context.calendar) } ?? "never", last.map { shortText($0.outcome) } ?? "-")
        }
        let lastRun = cell(last, width: CellWidth.lastRun)
        return ([job.id.rawValue, statusName(status, of: job), next, lastRun.text, agent.text], lastRun.cut || agent.cut)
    }
}
