import ArgumentParser
import Foundation
import JugiCore

struct Add: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Add a job.",
        discussion: """
            Give a schedule with one of --cron, --daily, --weekdays, or --hourly, and a prompt with \
            --prompt, --prompt-file, or standard input. To run a shell command instead of an agent, give it with \
            --command.
            """
    )

    @Argument(help: "Id for the job: lowercase letters, digits, and hyphens, such as daily-report.")
    var id: String

    @OptionGroup var options: JobOptions

    @Option(help: ArgumentHelp("Name of a heading in the menu bar panel. The panel shows the job after the jobs under it.", valueName: "name"))
    var heading: String?

    func run() throws {
        let context = Context.current()
        let id = try JobID(id)
        guard let schedule = try options.schedule() else {
            throw CommandError("Give a schedule with one of --cron, --daily, --weekdays, or --hourly.")
        }
        try options.checkCommandJob()
        let under = try heading.map { try context.store.readArrangement().heading(named: $0) }
        let prompt = try options.command ?? options.promptText() ?? promptFromStandardInput()
        var settings = JobSettings(schedule: schedule, cwd: context.currentDirectory.path)
        try options.apply(to: &settings, currentDirectory: context.currentDirectory)
        let job = try context.store.addJob(
            id, settings: settings, prompt: prompt, under: under, now: context.now, calendar: context.calendar
        )
        let place = heading.map { " under the heading \($0)" } ?? ""
        print("Added \(job.id)\(place). \(nextRunSentence(job, context))")
        printWarnings(job)
    }

    private func promptFromStandardInput() throws -> String {
        guard isatty(STDIN_FILENO) == 0 else {
            throw CommandError("Give a prompt with --prompt, --prompt-file, or standard input, or a shell command with --command.")
        }
        return readStandardInput()
    }
}

/// Warns about an effort or permission mode the job's agent does not know. The job keeps the value.
func printWarnings(_ job: Job) {
    for warning in job.settings.agent.adapter?.warnings(for: job.settings) ?? [] {
        writeToStandardError("Warning: \(warning)\n")
    }
}

/// When the job runs next, as jugi list shows it.
func nextRunSentence(_ job: Job, _ context: Context) -> String {
    guard job.enabled else { return "It is paused." }
    // A run record that cannot be read leaves the schedule to answer. jugi list and jugi show name the record.
    if case .needsAttention? = try? context.store.status(of: job, now: context.now, calendar: context.calendar) {
        return "It needs attention, so it waits until you run it with jugi run \(job.id)."
    }
    guard let next = job.settings.schedule.nextFire(after: context.now, in: context.calendar) else { return "It has no next run." }
    return "It runs next at \(localTime(next, context.calendar))."
}
