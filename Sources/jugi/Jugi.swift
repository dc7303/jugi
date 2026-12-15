import ArgumentParser
import Foundation
import JugiCore

@main
struct Jugi: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run Claude Code, Codex, and shell commands on a schedule.",
        version: jugiVersion,
        subcommands: [
            Add.self, List.self, Show.self, Edit.self, Pause.self, Resume.self, Remove.self,
            RunJob.self, Stop.self, ListRuns.self, Logs.self, Open.self, Stats.self, SchedulerCommand.self, DoctorCommand.self, TickCommand.self,
        ]
    )

    /// The runs that a tick starts share tick.log, and ArgumentParser writes the error that a command throws one byte at
    /// a time, so standard error is buffered by line, and each error is written in one piece.
    static func main() {
        setvbuf(stderr, nil, _IOLBF, 1 << 16)
        main(nil)
    }
}
