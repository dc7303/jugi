import ArgumentParser
import Foundation
import JugiCore

struct Open: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Continue a run's conversation with its agent in this terminal.",
        discussion: "Opens the newest run that was not skipped, unless you name a run. The agent runs in the job's working folder, with this terminal's environment and the job's env on top. A printed command leaves out the job's env."
    )

    @Argument(help: "Id of the job.")
    var id: String

    @Argument(help: ArgumentHelp("Id of the run.", valueName: "run"))
    var runName: String?

    @Flag(name: .customLong("print"), help: "Print the command instead of running it.")
    var printOnly = false

    func run() throws {
        let store = Context.current().store
        let id = try JobID(id)
        let job = try store.loadJob(id)
        guard job.settings.agent != .command else {
            throw CommandError("\(id) runs a command, which has no conversation to continue. See what it printed with jugi logs \(id).")
        }
        let (runID, record) = try chosenRun(store, of: id, named: runName)
        guard let record, let sessionID = record.sessionID else {
            throw CommandError("Run \(runID) of \(id) has no session id, because its agent did not start or reported none. Choose another run with jugi runs \(id).")
        }
        guard let adapter = record.agent.adapter else {
            throw CommandError("Run \(runID) of \(id) ran a command, which has no conversation to continue.")
        }
        let reopening = Reopening(session: sessionID, of: adapter, for: job.settings, terminal: ProcessInfo.processInfo.environment)
        let cwd = reopening.workingFolder
        let command = "cd \(shellQuoted(cwd)) && \(shellCommand(reopening.arguments))"
        if printOnly {
            print(command)
            if let notice = reopening.printNotice { writeToStandardError("Warning: \(notice)\n") }
            return
        }
        guard let executable = reopening.executable else {
            let path = reopening.jobEnvNames.contains("PATH") ? "the PATH that the job's env sets" : "your PATH"
            throw CommandError("Cannot find \(adapter.executableName) on \(path). Add its folder there, or run this yourself: \(command)")
        }
        guard chdir(cwd) == 0 else {
            throw CommandError("Cannot go to the working folder \(cwd): \(String(cString: strerror(errno))).")
        }
        let argv = reopening.arguments.map { strdup($0) } + [nil]
        let envp = reopening.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        execve(executable, argv, envp)
        throw CommandError("Cannot start \(executable): \(String(cString: strerror(errno))). Run this yourself: \(command)")
    }
}
