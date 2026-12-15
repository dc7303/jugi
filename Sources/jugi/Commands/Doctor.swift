import ArgumentParser
import Foundation
import JugiCore

struct DoctorCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check that due jobs start by themselves, and say what fixes each check that fails.",
        discussion: """
            The checks: the launchd entry, the environment that runs read from your login shell, each agent as the \
            enabled jobs use it, the enabled command jobs, and each job that needs attention. Jobs that share an agent \
            and an env get one dry run, which starts your login shell and the agent's login check, so the doctor takes \
            a few seconds. Command jobs that share an env get one dry run too, which starts only your login shell, as \
            a command has no login to check. Exits with 1 when any check fails.
            """
    )

    @Flag(help: "Print JSON.")
    var json = false

    func run() throws {
        let context = Context.current()
        let runner = Runner(
            store: context.store, account: try UserAccount.current(),
            callerEnvironment: ProcessInfo.processInfo.environment, now: Date.init, stopsOnSignals: false
        )
        let report = Doctor(control: context.scheduler, calendar: context.calendar) { try runner.dryRun($0, trigger: .manual) }.run()
        print(json ? report.json.serialized(expandedLevels: 2) : table(rows(report, context)))
        if report.exitCode != 0 { throw ExitCode(report.exitCode) }
    }

    private func rows(_ report: DoctorReport, _ context: Context) -> [[String]] {
        let scheduler = report.scheduler
        var rows: [[String]] = []
        if scheduler.passed, let program = scheduler.program, let beat = scheduler.heartbeat {
            rows.append(["ok", "scheduler", "launchd runs \(shellCommand([program, "tick"])) every minute. The last tick was at \(localTime(beat, context.calendar))."])
        } else {
            rows.append(["FAIL", "scheduler", findingsText(context.schedulerFindings(scheduler, command: "doctor"))])
        }

        switch report.environment {
        case .read(let modes):
            rows.append(["ok", "environment", "Runs read the environment of your login shell\(modes.isEmpty ? "" : " with \(modes.joined(separator: " and "))")."])
        case .failed(let message):
            rows.append(["FAIL", "environment", sentence(message)])
        case .notChecked where report.agents.isEmpty:
            rows.append(["skip", "environment", "Not checked, because no job is enabled."])
        case .notChecked:
            rows.append(["skip", "environment", "Not checked, because no dry run got as far as the shell."])
        }

        if report.agents.isEmpty { rows.append(["skip", "agents", "Not checked, because no job is enabled."]) }
        for agent in report.agents {
            let jobs = agent.jobs.map(\.rawValue).joined(separator: ", ")
            switch agent.finding {
            case .wouldStart(let command) where agent.agent == .command:
                rows.append(["ok", agent.agent.rawValue, "\(jobs): would start \(command.executable). A command job has no login to check."])
            case .wouldStart(let command):
                rows.append(["ok", agent.agent.rawValue, "\(jobs): would start \(command.executable), whose login check does not say it is logged out."])
            case .wouldEnd(let outcome):
                rows.append(["FAIL", agent.agent.rawValue, "\(jobs): \(fullTextAndFix(outcome)) Then run jugi doctor again."])
            case .dryRunFailed(let problem):
                rows.append(["FAIL", agent.agent.rawValue, "\(jobs): \(sentence(problem))"])
            }
        }

        if report.jobs.isEmpty { rows.append(["ok", "jobs", "No job needs attention."]) }
        for job in report.jobs {
            switch job {
            case .needsAttention(let id, let runID, let block, _):
                rows.append(["FAIL", "job \(id)", "Run \(runID) was \(blockText(block)): \(detailAndFix(block, then: "run jugi run \(id)"))"])
            case .unreadable(let id?, let problem):
                rows.append(["FAIL", "job \(id)", "\(sentence(problem)) Then run jugi doctor again."])
            case .unreadable(nil, let problem):
                rows.append(["FAIL", "jobs", "\(sentence(problem)) Then run jugi doctor again."])
            case .cannotCreateRuns(let id, _, let problem):
                rows.append(["FAIL", "job \(id)", "\(problem) Then run jugi doctor again."])
            }
        }
        return rows
    }
}
