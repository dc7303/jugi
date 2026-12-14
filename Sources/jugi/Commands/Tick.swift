import ArgumentParser
import Foundation
import JugiCore

struct TickCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tick",
        abstract: "Start the runs that are due now, as launchd does every minute.",
        discussion: """
            A tick writes the heartbeat, starts jugi run <job> --scheduled-for <time> for each job with a due fire \
            time without waiting for it, and once a day deletes what retention lists. Problems go to standard \
            error, which launchd sends to scheduler/tick.log. The tick exits with 1 when it could not write the \
            heartbeat, list the jobs, or start a due run, and with 2 when it could not write the heartbeat because \
            the disk is full. A job that cannot be read does not change the exit code, with or without --dry-run.
            """
    )

    @Flag(help: "Print what each job would do now, without starting or deleting anything.")
    var dryRun = false

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        let context = Context.current()
        let tick = Tick(
            store: context.store, now: context.now, calendar: context.calendar, program: Context.executablePath(),
            environment: ProcessInfo.processInfo.environment, start: startDetached
        )
        let report: TickReport
        if dryRun {
            report = tick.plan()
            for problem in report.problems { printError(problem) }
        } else {
            let time = Date.ISO8601FormatStyle().format(context.now)
            report = tick.run { writeToStandardError("\(time) jugi tick: \($0)\n") }
        }

        if json {
            print(report.json(now: context.now).serialized(expandedLevels: 2))
        } else if dryRun {
            print(report.jobs.isEmpty ? "No jobs." : table(report.jobs.map { [$0.id.rawValue, decisionText($0, context.calendar)] }))
        } else {
            let started = report.jobs.compactMap { job -> String? in
                guard let pid = job.pid, case .due(let fire)? = job.decision else { return nil }
                return "Started \(job.id) for \(localTime(fire, context.calendar)) as process \(pid)."
            }
            print(started.isEmpty ? "No run was due." : started.joined(separator: "\n"))
        }
        if !report.passed { throw ExitCode(report.exitCode) }
    }

    private func decisionText(_ job: JobTick, _ calendar: Calendar) -> String {
        guard let decision = job.decision else { return "cannot be read: \(job.problem ?? "unknown problem")" }
        let id = job.id
        func at(_ fire: Date) -> String { localTime(fire, calendar) }
        switch decision {
        case .due(let fire): return "due: a tick now starts its run for \(at(fire))."
        case .paused: return "paused."
        case .noFireTime: return "not due: the schedule has no fire time in the eight years up to now."
        case .claimed(let fire): return "not due: the run for \(at(fire)) has started already."
        case .beforeArmedAt(let fire): return "not due: its latest fire time, \(at(fire)), is not after its armedAt."
        case .tooLate(let fire): return "not due: its latest fire time, \(at(fire)), is more than catchUpMinutes ago."
        case .needsAttention(let fire): return "not due: it needs attention, so the run for \(at(fire)) waits. See why with jugi show \(id)."
        case .superseded(let fire, let run): return "not due: run \(run) stands in for the run for \(at(fire))."
        }
    }
}
