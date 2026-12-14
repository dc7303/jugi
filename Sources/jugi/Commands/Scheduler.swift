import ArgumentParser
import Foundation
import JugiCore

struct SchedulerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "scheduler",
        abstract: "Turn on or off the launchd entry that runs jugi tick every minute, or see whether it works.",
        discussion: "Each home has its own entry, so these commands act on the home that JUGI_HOME names, or ~/.jugi.",
        subcommands: [On.self, Off.self, Status.self]
    )

    struct On: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write the launchd entry and load it, so that due jobs start by themselves.",
            discussion: """
                The entry replaces any entry this home had, so run this again after you move or reinstall jugi. It \
                waits up to 10 seconds for the tick that launchd runs at load, and exits with 1 when no tick wrote the \
                id of the new entry into the heartbeat.
                """
        )

        @Option(help: ArgumentHelp("The jugi executable that launchd runs. By default, the path this jugi was started with.", valueName: "path"))
        var program: String?

        func run() throws {
            let context = Context.current()
            let control = context.scheduler
            let path = program.map { $0.hasPrefix("/") ? $0 : context.currentDirectory.path + "/" + $0 } ?? Context.executablePath()
            switch try noAnswerFails("scheduler on", { try control.turnOn(program: path) }) {
            case .ticked(let beat, let program):
                print("The scheduler is on: launchd runs \(shellCommand([program, "tick"])) every minute for \(context.store.home.path). The first tick ran at \(localTime(beat, context.calendar)).")
            case .noTick:
                printError("launchd loaded \(control.label), but within \(Int(control.tickWait)) seconds no tick wrote the id of this entry into the heartbeat. Read \(context.store.tickLog.path), then run jugi doctor.")
                throw ExitCode.failure
            }
        }
    }

    struct Off: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Unload the launchd entry and delete its file, so that no job starts by itself.",
            discussion: "It succeeds when there is nothing to remove."
        )

        func run() throws {
            let context = Context.current()
            let home = context.store.home.path
            let turnedOff = try noAnswerFails("scheduler off", context.scheduler.turnOff)
            print(turnedOff ? "The scheduler is off for \(home)." : "The scheduler was already off for \(home).")
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show the launchd entry and whether it works.",
            discussion: "Exits with 1 when the scheduler is off or does not work, and says what fixes it."
        )

        @Flag(help: "Print JSON.")
        var json = false

        func run() throws {
            let context = Context.current()
            let check = context.scheduler.check()
            if json {
                print(check.json.serialized(expandedLevels: 1))
            } else {
                let findings = context.schedulerFindings(check, command: "scheduler status")
                print(table([
                    ["Scheduler", check.passed ? "on" : check.isOff ? "off" : "not working"],
                    ["Home", context.store.home.path],
                    ["Label", check.label],
                    ["Entry file", check.file + (FileManager.default.fileExists(atPath: check.file) ? "" : " (none)")],
                    ["Program", check.program ?? "(none)"],
                    ["launchd", check.launchd.text],
                    ["Heartbeat", check.heartbeat.map { heartbeatText($0, context) } ?? "(none)"],
                ]))
                let cannotRun = context.store.jobChecks(now: context.now, calendar: context.calendar).attention.filter(\.cannotRun)
                let notes = (findings.isEmpty ? [] : [findingsText(findings)]) + (cannotRun.isEmpty ? [] : [cannotRunText(cannotRun)])
                if !notes.isEmpty {
                    print()
                    print(notes.joined(separator: "\n"))
                }
            }
            if !check.passed { throw ExitCode.failure }
        }

        /// A heartbeat ahead of the clock, as after the clock was set back, says by how much.
        private func heartbeatText(_ beat: Date, _ context: Context) -> String {
            let when = localTime(beat, context.calendar)
            return beat > context.now ? "\(when) (\(duration(from: context.now, to: beat)) after now)" : "\(when) (\(duration(from: beat, to: context.now)) ago)"
        }

        /// The jobs do not change whether the scheduler works, as the health that the menu bar app reads does not.
        private func cannotRunText(_ jobs: [JobAttention]) -> String {
            let ids = jobs.compactMap(\.id?.rawValue)
            guard ids.count == jobs.count else { return "The jobs cannot be listed. jugi doctor shows why." }
            return "\(ids.count) \(ids.count == 1 ? "job" : "jobs") cannot run: \(ids.joined(separator: ", ")). jugi doctor shows why."
        }
    }
}

/// Runs `body`, and when launchctl does not answer, says so with the fix and exits with 1.
func noAnswerFails<T>(_ command: String, _ body: () throws -> T) throws -> T {
    do {
        return try body()
    } catch let timeout as LaunchctlTimeout {
        printError("\(timeout) \(noAnswerFix(command))")
        throw ExitCode.failure
    }
}

extension Context {
    /// `command` is the jugi command that asked, which the fix for a launchctl that does not answer names.
    func schedulerFindings(_ check: SchedulerCheck, command: String) -> [Finding] {
        check.findings(store: store, userHome: userHome, now: now, calendar: calendar, command: command)
    }
}
