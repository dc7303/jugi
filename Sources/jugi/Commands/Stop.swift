import ArgumentParser
import Foundation
import JugiCore

struct Stop: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop the run of a job that is going.",
        discussion: """
            It sends SIGTERM to the jugi run of the job, which stops the agent or the command and records the run as \
            stopped, and it returns once the run has ended. The job's next scheduled time runs as usual. Exits with 0 \
            when the job is not running, and with 1 when the run is still going \(Store.stopPatience.components.seconds) \
            seconds after the stop.
            """
    )

    @Argument(help: "Id of the job.")
    var id: String

    func run() throws {
        let id = try JobID(id)
        switch try Context.current().store.stopRun(of: id) {
        case .notRunning: print("\(id) is not running.")
        case .stopped(let run) where run.outcome == Runner.interrupted: print("Stopped \(id).")
        case .stopped(let run): print("The run of \(id) has ended: \(shortText(run.outcome ?? .interrupted)).")
        }
    }
}
