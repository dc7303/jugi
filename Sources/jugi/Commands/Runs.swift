import ArgumentParser
import Foundation
import JugiCore

struct ListRuns: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "runs", abstract: "List a job's runs, newest first.")

    @Argument(help: "Id of the job.")
    var id: String

    @Option(help: "Show at most this many runs.")
    var limit = 20

    @Flag(help: "Print JSON.")
    var json = false

    func validate() throws {
        guard limit >= 1 else { throw ValidationError("--limit must be at least 1.") }
    }

    func run() throws {
        let context = Context.current()
        let id = try JobID(id)
        let job = try context.store.loadJob(id)
        let runs = try newestRuns(context.store, of: id, limit: limit)
        let problems = runs.compactMap { run -> String? in
            if case .failure(let error) = run.record { "\(error)" } else { nil }
        }
        if json {
            print(runsJSON(runs).serialized(expandedLevels: 2))
        } else if runs.isEmpty {
            print("\(id) has not run yet. Start a run with jugi run \(id).")
        } else {
            let status = try? context.store.status(of: job, now: context.now, calendar: context.calendar)
            let (rows, note) = runRows(runs, of: id, status: status, context)
            print(table([["RUN", "TRIGGER", "STARTED", "TOOK", "OUTCOME"]] + rows))
            if let note { print(note) }
        }
        for problem in problems { printError(problem) }
        if !problems.isEmpty { throw ExitCode.failure }
    }
}
