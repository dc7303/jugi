import ArgumentParser
import Foundation
import JugiCore

struct Logs: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show what the agent did in a run, or what the command printed.",
        discussion: "Shows the newest run that was not skipped, unless you name a run. See the run ids with jugi runs."
    )

    @Argument(help: "Id of the job.")
    var id: String

    @Argument(help: ArgumentHelp("Id of the run.", valueName: "run"))
    var runName: String?

    @Flag(help: """
        Print the run's output unchanged, with any control characters it holds: events.jsonl of an agent, or output.log \
        of a command.
        """)
    var raw = false

    @Flag(help: "Print stderr.log, the agent's error output, unchanged, with any control characters it holds. A command's error output is in output.log.")
    var stderr = false

    func validate() throws {
        guard !(raw && stderr) else { throw ValidationError("Give only one of --raw and --stderr.") }
    }

    func run() throws {
        let context = Context.current()
        let store = context.store
        let id = try JobID(id)
        let job = try store.loadJob(id)
        let (runID, record) = try chosenRun(store, of: id, named: runName)
        func contents(_ file: RunFile) -> Data? {
            FileManager.default.contents(atPath: store.url(of: file, in: runID, of: id).path)
        }
        let deleted = "jugi deleted the logs of this run when they passed the days that the job kept logs"
        let agent = record?.agent ?? job.settings.agent
        let runs = agent == .command ? "command" : "agent"
        let output: RunFile = agent == .command ? .output : .events
        if raw || stderr {
            if stderr && agent == .command {
                throw CommandError("A command's error output goes to output.log with the rest of what it prints, in the order written. See it with jugi logs \(id) \(runID).")
            }
            let file: RunFile = raw ? output : .stderr
            guard let data = contents(file) else {
                if store.logWasDeleted(file, in: runID, of: id) {
                    throw CommandError("Run \(runID) has no \(file.rawValue) any more: \(deleted). See its outcome with jugi logs \(id) \(runID).")
                }
                throw CommandError("Run \(runID) has no \(file.rawValue), because its \(runs) did not start.")
            }
            do {
                try FileHandle.standardOutput.write(contentsOf: data)
            } catch {
                let reason = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)
                    .flatMap { $0.domain == NSPOSIXErrorDomain ? String(cString: strerror(Int32($0.code))) : nil } ?? error.localizedDescription
                throw CommandError("Cannot write \(file.rawValue) to standard output: \(reason).")
            }
            return
        }

        let trigger = record.map { if case .scheduled = $0.trigger { "scheduled" } else { "manual" } } ?? "claimed"
        let started = record.map { ", started \(localTime($0.startedAt, context.calendar))" } ?? ""
        let outcome = record.flatMap(\.outcome).map { ": \(fullText($0))" } ?? ""
        print("Run \(runID) of \(id), \(trigger)\(started)\(outcome)")
        print()
        guard let log = contents(output) else {
            if store.logWasDeleted(output, in: runID, of: id) {
                print("\(deleted).")
                print("Its record remains: the line above, jugi runs \(id), and jugi stats \(id) read it.")
                return
            }
            print("The \(runs) did not start in this run.")
            if let precheck = contents(.precheck) {
                print("The precheck printed:")
                print(plainText(String(decoding: precheck, as: UTF8.self)), terminator: "")
            } else if store.logWasDeleted(.precheck, in: runID, of: id) {
                print("jugi deleted what the precheck printed when it passed the days that the job kept logs.")
            }
            return
        }
        guard let adapter = agent.adapter else {
            let text = plainText(String(decoding: log, as: UTF8.self))
            if text.isEmpty {
                print("The command printed nothing.")
            } else {
                print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
            }
            return
        }
        print(adapter.readableLog(of: log).map(plainText).joined(separator: "\n"))
    }
}
