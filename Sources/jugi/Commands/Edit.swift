import ArgumentParser
import JugiCore

struct Edit: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Change a job.",
        discussion: """
            Takes the same options as add and changes only the ones you give. A new schedule starts the job \
            afresh: fire times and runs before now stop counting.
            """
    )

    @Argument(help: "Id of the job.")
    var id: String

    @OptionGroup var options: JobOptions

    @Option(help: ArgumentHelp("Remove an environment variable. Repeat it to remove more.", valueName: "KEY"))
    var unsetEnv: [String] = []

    @Flag(help: "Remove every extra argument.")
    var clearExtraArgs = false

    func run() throws {
        guard !options.givesNothing || !unsetEnv.isEmpty || clearExtraArgs else {
            throw CommandError("Nothing to change. Give at least one option, such as --daily 09:00.")
        }
        let context = Context.current()
        let id = try JobID(id)
        let job = try context.store.editJob(id, prompt: options.promptText(), now: context.now, calendar: context.calendar) { settings in
            if clearExtraArgs { settings.extraArgs = [] }
            try options.apply(to: &settings, currentDirectory: context.currentDirectory)
            for key in unsetEnv { try settings.unsetEnv(key) }
        }
        print("Updated \(job.id). \(nextRunSentence(job, context))")
        printWarnings(job)
    }
}
