import ArgumentParser
import JugiCore

struct Pause: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Stop jobs from running at their scheduled times.",
        discussion: """
            Pausing also clears a job that needs attention: runs before now stop counting. A run that ends \
            blocked after the pause, such as one started with jugi run, makes the job need attention while it \
            stays paused. A job that cannot be paused does not keep the others from it. Exits with 1 when any \
            job failed.
            """
    )

    @Argument(help: "Ids of the jobs.")
    var ids: [String]

    func run() throws {
        let context = Context.current()
        try forEachJob(ids) { id in
            let job = try context.store.pauseJob(id, now: context.now)
            print("Paused \(job.id). Run jugi resume \(job.id) to turn it back on.")
        }
    }
}

struct Resume: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Turn paused jobs back on.",
        discussion: """
            Resuming also clears a job that needs attention: runs before now stop counting. A job that cannot be \
            resumed does not keep the others from it. Exits with 1 when any job failed.
            """
    )

    @Argument(help: "Ids of the jobs.")
    var ids: [String]

    func run() throws {
        let context = Context.current()
        try forEachJob(ids) { id in
            let job = try context.store.resumeJob(id, now: context.now)
            print("Resumed \(job.id). \(nextRunSentence(job, context))")
        }
    }
}

/// Calls `body` with each id in order once every id is valid, and says why a job failed without stopping there.
private func forEachJob(_ ids: [String], _ body: (JobID) throws -> Void) throws {
    var failed = false
    for id in try ids.map(JobID.init) {
        do {
            try body(id)
        } catch {
            printError("\(error)")
            failed = true
        }
    }
    if failed { throw ExitCode.failure }
}

struct Remove: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rm", abstract: "Remove a job and its runs.")

    @Argument(help: "Id of the job.")
    var id: String

    func run() throws {
        let id = try JobID(id)
        let store = Context.current().store
        do {
            switch try store.removeJobOrLeftovers(id) {
            case .job: print("Removed \(id) and its runs.")
            case .leftovers: print("Removed what was left of \(id).")
            }
        } catch JugiError.jobRunning where (try? store.loadJob(id)) != nil {
            // What is left of a job without job.json has no job that jugi stop can stop.
            throw CommandError("\(id) is running. Stop the run with jugi stop \(id), then run jugi rm \(id) again.")
        }
    }
}
