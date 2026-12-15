import ArgumentParser
import Foundation
import JugiCore

struct RunJob: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a job now and record what happened.",
        discussion: """
            The run gets the environment of your login shell and the job's env, never the environment of the \
            command that started it. Exit codes: 0 succeeded, 1 failed or timed out, 2 blocked, 3 nothing ran \
            (skipped, already claimed, not enabled, armed at or after the fire time, or no job has that id).
            """
    )

    @Argument(help: "Id of the job.")
    var id: String

    @Option(help: ArgumentHelp("Run the job for this fire time, as the scheduler does, such as 2026-12-08T09:00:00Z.", valueName: "time"))
    var scheduledFor: String?

    @Flag(help: "Print the command the run would start, without starting it or writing anything.")
    var dryRun = false

    @Flag(help: "Print the run's final run.json, or with --dry-run what command.json would hold.")
    var json = false

    func validate() throws {
        // Here rather than in run(), so that the usage after the error is this command's.
        if let scheduledFor { _ = try fireTime(scheduledFor) }
    }

    func run() throws {
        let context = Context.current()
        let id = try JobID(id)
        let trigger = try scheduledFor.map { Trigger.scheduled(for: try fireTime($0)) } ?? .manual
        // A reader that went away must not end the run halfway.
        signal(SIGPIPE, SIG_IGN)
        let runner = Runner(
            store: context.store, account: try UserAccount.current(),
            callerEnvironment: ProcessInfo.processInfo.environment, now: Date.init, stopsOnSignals: !dryRun
        )
        do {
            let code = dryRun
                ? try printDryRun(runner.dryRun(id, trigger: trigger), of: context.store.loadJob(id), context)
                : try printRun(runner, id, trigger, context)
            if code != 0 { throw ExitCode(code) }
        } catch JugiError.jobNotFound(let id) {
            printError(JugiError.jobNotFound(id).description)
            throw ExitCode(RunExitCode.nothingRan.rawValue)
        }
    }

    private func printRun(_ runner: Runner, _ id: JobID, _ trigger: Trigger, _ context: Context) throws -> Int32 {
        let report = try runner.run(id, trigger: trigger) { run in
            guard !json else { return }
            let settings = [run.model.map { "model \($0)" }, run.effort.map { "effort \($0)" }].compactMap { $0 }
            let program = run.agent == .command ? "/bin/sh" : run.agent.rawValue
            print("Running \(id) with \(program)\(settings.isEmpty ? "" : " (\(settings.joined(separator: ", ")))") as run \(run.id).")
            // Standard output to a pipe or a file is buffered until the run ends.
            fflush(nil)
        }
        switch report {
        case .notStarted(let reason):
            let line = notStartedText(reason, id)
            if json { printError(line) } else { print(line) }
            return RunExitCode.nothingRan.rawValue
        case .recorded(let run):
            print(json ? run.json.serialized(expandedLevels: 1) : endLine(run, context.store))
            return RunExitCode(run.outcome ?? .interrupted).rawValue
        }
    }

    private func printDryRun(_ report: DryRunReport, of job: Job, _ context: Context) -> Int32 {
        let runsCommand = job.settings.agent == .command
        switch report {
        case .notStarted(let reason):
            printError(notStartedText(reason, job.id))
            return RunExitCode.nothingRan.rawValue
        case .wouldEnd(let outcome):
            printError("The run would end before the \(runsCommand ? "command" : "agent") starts: \(fullTextAndFix(outcome))")
            return RunExitCode(outcome).rawValue
        case .wouldStart(let command):
            if json {
                print(command.json.serialized(expandedLevels: 1))
                return 0
            }
            print("Would run in \(command.cwd):")
            print(shellCommand([command.executable] + command.arguments))
            let jobEnv = command.jobEnvNames.isEmpty ? "" : ", with the job's \(command.jobEnvNames.joined(separator: ", ")) on top"
            let input = runsCommand ? "Nothing goes on standard input." : "The prompt goes on standard input."
            print("\(input) The environment comes from \(command.shell)\(jobEnv).")
            return 0
        }
    }

    /// The outcome and the next command to try.
    private func endLine(_ run: Run, _ store: Store) -> String {
        let took = run.endedAt.map { duration(from: run.startedAt, to: $0) } ?? "-"
        let agentStarted = store.agentStarted(in: run.id, of: run.jobID)
        let job = run.jobID
        let outcome = run.outcome ?? .interrupted
        switch outcome {
        case .succeeded(let summary):
            return "Succeeded in \(took): \(sentence(summary)) See what it did with jugi logs \(job)."
        case .blocked(let block):
            return "\(blockText(block).capitalizedFirst): \(detailAndFix(block, then: "run jugi run \(job)"))"
        case Runner.interrupted:
            return "Interrupted after \(took). Start it again with jugi run \(job)."
        case .failed(_, let message) where agentStarted && run.agent == .command:
            return "\(shortText(outcome).capitalizedFirst) in \(took): \(sentence(message)) See what it printed with jugi logs \(job) \(run.id)."
        case .failed(_, let message) where agentStarted:
            return "\(shortText(outcome).capitalizedFirst) in \(took): \(sentence(message)) See its error output with jugi logs \(job) \(run.id) --stderr."
        case .failed(_, let message):
            return "\(shortText(outcome).capitalizedFirst): \(sentence(message)) Fix that, then run jugi run \(job)."
        case .timedOut:
            return "Timed out after \(took). See what it did with jugi logs \(job) \(run.id), or allow more time with jugi edit \(job) --timeout-minutes <minutes>."
        case .skipped(.overlap):
            return "Skipped: the previous run of \(job) was still going. See it with jugi show \(job)."
        case .skipped(.stale):
            return "Skipped: a newer run of \(job) had already run."
        }
    }

    private func notStartedText(_ reason: NotStarted, _ id: JobID) -> String {
        switch reason {
        case .paused: "\(id) is paused, so its scheduled run did not start. Turn it back on with jugi resume \(id)."
        case .beforeArmedAt:
            "\(id) was added, resumed, or rescheduled at or after \(scheduledFor ?? "this fire time"), so jugi does not run that fire time. Start a run now with jugi run \(id)."
        case .alreadyClaimed: "Another attempt already started the run of \(id) for \(scheduledFor ?? "this time"), so this one did not."
        case .jobGone: "\(id) was removed while its run was starting, so the run did not start."
        }
    }

    private func fireTime(_ text: String) throws -> Date {
        guard let date = try? Date.ISO8601FormatStyle().parse(text) else {
            throw ValidationError("--scheduled-for needs an ISO 8601 time in UTC, such as 2026-12-08T09:00:00Z, but got '\(text)'.")
        }
        return date
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
