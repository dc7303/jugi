import Foundation
@testable import JugiCore
import Testing

/// jugi rm refuses a running job and names jugi stop. jugi stop returns once the run has ended, a second jugi stop
/// finds nothing to stop, and every command that words the run for a person says stopped, while the JSON keeps the
/// stored values.
@Test func jugiStopStopsTheRunAndEveryCommandWordsItAsStopped() throws {
    try withTemporaryFolder { folder in
        let fixture = try StopFixture(in: folder)
        let jugi = fixture.jugi
        let run = try fixture.startRun()
        defer { run.end() }

        let remove = try jugi.run("rm", "daily-report")
        #expect(remove.status == 1)
        #expect(remove.errors == "Error: daily-report is running. Stop the run with jugi stop daily-report, then run jugi rm daily-report again.\n")
        #expect(throws: Never.self) { try fixture.store.loadJob(fixture.id) }

        let stop = try jugi.run("stop", "daily-report")
        #expect(stop.status == 0)
        #expect(stop.output == "Stopped daily-report.\n")
        #expect(!run.isRunning, "jugi stop returned before jugi run ended")
        #expect(run.wait() == RunExitCode.failedOrTimedOut.rawValue)
        let lastLine = run.printed.split(separator: "\n").last.map(String.init) ?? ""
        #expect(lastLine.hasPrefix("Stopped after "))
        #expect(lastLine.hasSuffix(" Start it again with jugi run daily-report."))

        let again = try jugi.run("stop", "daily-report")
        #expect(again.status == 0)
        #expect(again.output == "daily-report is not running.\n")

        let stopped = try fixture.newestRun()
        let runs = try jugi.run("runs", "daily-report").output
        #expect(runs.contains("stopped") && !runs.contains("interrupted"), "jugi runs printed: \(runs)")
        let list = try jugi.run("list").output
        #expect(list.contains("stopped") && !list.contains("interrupted"), "jugi list printed: \(list)")
        let show = try jugi.run("show", "daily-report").output
        #expect(show.contains("Last run \(stopped.id) stopped.") && !show.contains("interrupted"), "jugi show printed: \(show)")
        let logs = try jugi.run("logs", "daily-report").output
        #expect(logs.contains("\(stopped.id) of daily-report, manual, started ") && logs.contains(": stopped\n"), "jugi logs printed: \(logs)")

        for json in [try jugi.run("runs", "daily-report", "--json").output, try jugi.run("show", "daily-report", "--json").output] {
            #expect(json.contains("\"interrupted\"") && !json.contains("stopped"), "the JSON was: \(json)")
        }
    }
}

@Test func jugiStopOfAnUnknownJobGivesTheErrorOfEveryCommand() throws {
    try withTemporaryFolder { folder in
        let jugi = BuiltJugi(home: folder)
        let stop = try jugi.run("stop", "weekly-digest")
        let pause = try jugi.run("pause", "weekly-digest")
        #expect(stop.status == 1)
        #expect(stop.output.isEmpty)
        #expect(stop.errors == pause.errors)
        #expect(stop.errors == "Error: \(JugiError.jobNotFound(try JobID("weekly-digest")))\n")
    }
}
