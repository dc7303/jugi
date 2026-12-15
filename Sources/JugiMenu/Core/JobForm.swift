import Foundation
import JugiCore

public struct JobForm: Equatable, Sendable {
    public enum Repeats: String, CaseIterable, Sendable {
        case hourly
        case daily
        case weekdays
        case custom

        public var title: String {
            switch self {
            case .hourly: "Every hour"
            case .daily: "Every day"
            case .weekdays: "Weekdays"
            case .custom: "Custom"
            }
        }
    }

    public let editing: JobID?
    public var id: String {
        get { typedID }
        set {
            guard editing == nil else { return }
            typedID = newValue
            idFollowsName = false
        }
    }
    public var name: String {
        didSet { if idFollowsName { typedID = Self.id(fromName: name) } }
    }
    public var agent: Agent
    /// Empty for the agent's default.
    public var model: String
    /// Empty for the agent's default.
    public var effort: String
    public var repeats: Repeats {
        didSet {
            if repeats == .custom, oldValue != .custom, let schedule = try? self.schedule(oldValue) { cron = schedule.expression }
        }
    }
    /// HH:MM, for every day and weekdays.
    public var time: String
    public var cron: String
    public var cwd: String
    public var prompt: String
    /// The shell command of a command job, in place of the prompt.
    public var command: String
    public var precheck: String
    public var timeoutMinutes: String
    public var catchUpMinutes: String
    public var historyDays: String
    public var logDays: String
    /// Empty for the agent's own setting.
    public var permission: String
    /// One KEY=VALUE per line, without the variables in `kept`.
    public var env: String
    /// One argument per line.
    public var extraArgs: String
    /// The settings of the job that the form cannot show as they are.
    public let kept: Kept
    /// The headings of the panel that a new job can go under, from the top down. None in the form of a job.
    public let headings: [Heading]
    /// The heading that a new job goes under, or nil for the jobs above every heading.
    public var heading: HeadingID?

    private var typedID: String
    private var idFollowsName: Bool
    /// The job the form opened and its fields as the form showed them, so that a save changes only what the person changed.
    private var opened: Opened?

    /// `heading` counts only when it is one of `headings`.
    public init(headings: [Heading] = [], under heading: HeadingID? = nil) {
        let defaults = JobSettings(schedule: .daily(at: try! TimeOfDay(parsing: "09:00")), cwd: "")
        self.headings = headings
        self.heading = headings.contains { $0.id == heading } ? heading : nil
        editing = nil
        typedID = ""
        idFollowsName = true
        name = ""
        agent = defaults.agent
        model = ""
        effort = ""
        repeats = .daily
        time = "09:00"
        cron = defaults.schedule.expression
        cwd = ""
        prompt = ""
        command = ""
        precheck = ""
        timeoutMinutes = String(defaults.timeoutMinutes)
        catchUpMinutes = String(defaults.catchUpMinutes)
        historyDays = String(defaults.historyDays)
        logDays = String(defaults.logDays)
        permission = ""
        env = ""
        extraArgs = ""
        kept = Kept()
    }

    /// `prompt` is what the job's prompt.md holds, which is the command of a command job.
    public init(job: Job, prompt: String) {
        let settings = job.settings
        headings = []
        heading = nil
        editing = job.id
        typedID = job.id.rawValue
        idFollowsName = false
        name = settings.name
        agent = settings.agent
        model = settings.model ?? ""
        effort = settings.effort ?? ""
        (repeats, time) = Self.preset(of: settings.schedule)
        cron = settings.schedule.expression
        cwd = settings.cwd
        self.prompt = settings.agent == .command ? "" : prompt
        command = settings.agent == .command ? prompt : ""
        precheck = settings.precheck ?? ""
        timeoutMinutes = String(settings.timeoutMinutes)
        catchUpMinutes = String(settings.catchUpMinutes)
        historyDays = String(settings.historyDays)
        logDays = String(settings.logDays)
        permission = settings.permission ?? ""
        let kept = Kept(settings)
        self.kept = kept
        env = settings.env.filter { kept.variables[$0.key] == nil }.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        extraArgs = settings.extraArgs.joined(separator: "\n")
        opened = Opened(job: job, fields: fields)
    }

    public static func id(fromName name: String) -> String {
        var id = ""
        var separated = false
        for scalar in name.lowercased().unicodeScalars {
            guard ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) else {
                separated = true
                continue
            }
            if separated, !id.isEmpty { id += "-" }
            id.unicodeScalars.append(scalar)
            separated = false
        }
        var short = id.prefix(63)
        while short.last == "-" { short = short.dropLast() }
        return String(short)
    }

    public var effortChoices: [String] { choices(agent.adapter?.knownEfforts ?? [], keeping: effort) }

    public var permissionChoices: [String] { choices(agent.adapter?.knownPermissions ?? [], keeping: permission) }

    /// A job keeps its kind, so the form for a job offers only the agents, or only the command.
    public var agentChoices: [Agent] {
        guard let opened else { return Agent.allCases }
        return opened.job.settings.agent == .command ? [.command] : Agent.agents
    }

    /// The model, the effort, the permission mode, and the extra arguments count only for an agent.
    public var runsAgent: Bool { agent != .command }

    public enum Preview: Equatable, Sendable {
        case nextRun(String)
        case problem(String)
    }

    public func preview(now: Date, calendar: Calendar) -> Preview {
        do {
            let schedule = try self.schedule(repeats)
            guard let next = schedule.nextFire(after: now, in: calendar) else {
                return .problem(JugiError.scheduleNeverFires(schedule.expression).description)
            }
            return .nextRun("Next run \(TimeWords(now: now, calendar: calendar).text(next))")
        } catch {
            return .problem(error.message)
        }
    }

    /// Adds the job, or changes the fields of the job that the person changed. When nothing changed, it writes nothing.
    public func save(to store: Store, now: Date, calendar: Calendar) throws(FormError) -> Job {
        do {
            switch try plan(in: store) {
            case .add(let id, let settings, let text):
                return try store.addJob(id, settings: settings, prompt: text, under: heading, now: now, calendar: calendar)
            case .edit(let job, let changes, let text):
                guard !changes.isEmpty || text != nil else { return job }
                return try store.editJob(job.id, prompt: text, now: now, calendar: calendar) { settings in
                    for change in changes { change(&settings) }
                }
            }
        } catch {
            throw FormError(error)
        }
    }

    /// Throws what a save refuses before it writes anything. The store's own checks, such as whether the working folder
    /// exists, come after.
    public func check(in store: Store) throws(FormError) {
        _ = try plan(in: store)
    }

    /// `text` is what prompt.md gets: the prompt, or the command of a command job.
    private enum Plan {
        case add(JobID, JobSettings, text: String)
        case edit(Job, [(inout JobSettings) -> Void], text: String?)
    }

    /// The fields of an agent that the form hides for a command job count only for an agent job, also when typed before
    /// the person chose the command.
    private func plan(in store: Store) throws(FormError) -> Plan {
        guard let opened else {
            let name = try nonBlankName()
            let id = try newID(in: store)
            var settings = JobSettings(name: name, schedule: try schedule(repeats), cwd: try folder())
            settings.agent = agent
            if runsAgent {
                settings.model = model
                settings.effort = effort
                settings.permission = permission
                settings.extraArgs = arguments()
            }
            settings.precheck = precheck
            settings.timeoutMinutes = try wholeNumber(timeoutMinutes, .timeoutMinutes, "Time limit", unit: "minute")
            settings.catchUpMinutes = try wholeNumber(catchUpMinutes, .catchUpMinutes, "Catch-up window", unit: "minute")
            settings.historyDays = try wholeNumber(historyDays, .historyDays, "Keep history", unit: "day")
            settings.logDays = try wholeNumber(logDays, .logDays, "Keep logs", unit: "day")
            settings.env = try variables()
            return .add(id, settings, text: runsAgent ? prompt : command)
        }
        // A field keeps the job's value exactly unless the person changed it, because the form shows some values in a
        // way that reads back differently, such as 0 9 * * 1,2,3,4,5 as weekdays at 09:00.
        let shown = opened.fields
        var changes: [(inout JobSettings) -> Void] = []
        func change<Value>(_ setting: WritableKeyPath<JobSettings, Value>, _ value: Value) {
            changes.append { $0[keyPath: setting] = value }
        }
        if name != shown.name { change(\.name, try nonBlankName()) }
        if agent != shown.agent { change(\.agent, agent) }
        if runsAgent, model != shown.model { change(\.model, model) }
        if runsAgent, effort != shown.effort { change(\.effort, effort) }
        if chosenSchedule != shown.chosenSchedule { change(\.schedule, try schedule(repeats)) }
        if !kept.cwd, cwd != shown.cwd { change(\.cwd, try folder()) }
        if precheck != shown.precheck { change(\.precheck, precheck) }
        if timeoutMinutes != shown.timeoutMinutes {
            change(\.timeoutMinutes, try wholeNumber(timeoutMinutes, .timeoutMinutes, "Time limit", unit: "minute"))
        }
        if catchUpMinutes != shown.catchUpMinutes {
            change(\.catchUpMinutes, try wholeNumber(catchUpMinutes, .catchUpMinutes, "Catch-up window", unit: "minute"))
        }
        if historyDays != shown.historyDays {
            change(\.historyDays, try wholeNumber(historyDays, .historyDays, "Keep history", unit: "day"))
        }
        if logDays != shown.logDays { change(\.logDays, try wholeNumber(logDays, .logDays, "Keep logs", unit: "day")) }
        if runsAgent, permission != shown.permission { change(\.permission, permission) }
        if env != shown.env { change(\.env, try variables().merging(kept.variables) { typed, _ in typed }) }
        if runsAgent, !kept.extraArgs, extraArgs != shown.extraArgs { change(\.extraArgs, arguments()) }
        let (text, shownText) = runsAgent ? (prompt, shown.prompt) : (command, shown.command)
        return .edit(opened.job, changes, text: text == shownText ? nil : text)
    }

    /// The fields as the form shows them, to tell at a save which ones the person changed.
    private var fields: Fields {
        Fields(
            name: name, agent: agent, model: model, effort: effort, chosenSchedule: chosenSchedule, cwd: cwd, prompt: prompt,
            command: command, precheck: precheck, timeoutMinutes: timeoutMinutes, catchUpMinutes: catchUpMinutes,
            historyDays: historyDays, logDays: logDays, permission: permission, env: env, extraArgs: extraArgs
        )
    }

    /// The time counts only for every day and weekdays, and the cron expression only for a custom schedule.
    private var chosenSchedule: String {
        switch repeats {
        case .hourly: repeats.rawValue
        case .daily, .weekdays: "\(repeats.rawValue) \(time)"
        case .custom: "\(repeats.rawValue) \(cron)"
        }
    }

    private func nonBlankName() throws(FormError) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw FormError(.name, "The name is empty. Give the job a name.") }
        return name
    }

    private func newID(in store: Store) throws(FormError) -> JobID {
        guard !id.isEmpty else {
            throw FormError(
                .id,
                "Type an ID for the job, such as daily-report. An ID holds lowercase letters a to z, digits, and hyphens, so the form makes one only from a name that has them."
            )
        }
        guard let jobID = try? JobID(id) else { throw FormError(JugiError.invalidJobID(id)) }
        if (try? store.jobIDs())?.contains(jobID) == true { throw FormError(JugiError.jobExists(jobID)) }
        return jobID
    }

    private func folder() throws(FormError) -> String {
        let folder = cwd.trimmingCharacters(in: .newlines)
        guard !folder.allSatisfy(\.isWhitespace) else { throw FormError(.cwd, "Choose the folder the job runs in.") }
        // The app has no current folder that a person chose, so a relative path stays relative, and saving refuses it.
        return JobSettings.workingFolder(folder, relativeTo: nil)
    }

    private func arguments() -> [String] {
        extraArgs.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.map(String.init)
    }

    private func schedule(_ repeats: Repeats) throws(FormError) -> CronSchedule {
        do {
            switch repeats {
            case .hourly:
                return .hourly
            case .daily:
                return try .daily(at: TimeOfDay(parsing: time.trimmingCharacters(in: .whitespaces)))
            case .weekdays:
                return try .weekdays(at: TimeOfDay(parsing: time.trimmingCharacters(in: .whitespaces)))
            case .custom:
                return try CronSchedule(cron)
            }
        } catch {
            throw FormError(error)
        }
    }

    private func wholeNumber(_ text: String, _ field: FormError.Field, _ label: String, unit: String) throws(FormError) -> Int {
        guard let number = Int(text.trimmingCharacters(in: .whitespaces)) else {
            throw FormError(field, "\(label) needs a whole number of \(unit)s, but it is '\(text)'.")
        }
        guard number >= 1 else { throw FormError(field, "\(label) must be at least 1 \(unit), but it is \(number).") }
        return number
    }

    private func variables() throws(FormError) -> [String: String] {
        var variables: [String: String] = [:]
        for line in env.split(whereSeparator: \.isNewline) where !line.allSatisfy(\.isWhitespace) {
            guard let equals = line.firstIndex(of: "=") else {
                throw FormError(.env, "Write each variable as KEY=VALUE on a line of its own. '\(line)' has no =.")
            }
            variables[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
        return variables
    }

    private func choices(_ known: [String], keeping current: String) -> [String] {
        [""] + known + (current.isEmpty || known.contains(current) ? [] : [current])
    }

    private static func preset(of schedule: CronSchedule) -> (Repeats, String) {
        let otherwise = "09:00"
        if schedule.firesAtTheSameTimes(as: .hourly) { return (.hourly, otherwise) }
        let fields = schedule.expression.split(separator: " ")
        guard let minute = Int(fields[0]), let hour = Int(fields[1]),
              let time = try? TimeOfDay(parsing: String(format: "%02d:%02d", hour, minute))
        else { return (.custom, otherwise) }
        let text = String(format: "%02d:%02d", time.hour, time.minute)
        if schedule.firesAtTheSameTimes(as: .daily(at: time)) { return (.daily, text) }
        if schedule.firesAtTheSameTimes(as: .weekdays(at: time)) { return (.weekdays, text) }
        return (.custom, otherwise)
    }

    /// Settings that the form cannot show as they are, such as an environment value with a line break. A save keeps
    /// them, and the form says to change them with jugi edit.
    public struct Kept: Equatable, Sendable {
        /// The working folder holds a line break.
        public var cwd = false
        /// Environment variables whose values hold a line break. The environment field leaves them out.
        public var variables: [String: String] = [:]
        /// An extra argument is blank or holds a line break.
        public var extraArgs = false

        init() {}

        init(_ settings: JobSettings) {
            cwd = settings.cwd.contains(where: \.isNewline)
            variables = settings.env.filter { $0.value.contains(where: \.isNewline) }
            extraArgs = settings.extraArgs.contains { $0.allSatisfy(\.isWhitespace) || $0.contains(where: \.isNewline) }
        }
    }

    /// What the form says under a field whose value it keeps.
    public func keptNote(_ field: FormError.Field) -> String? {
        guard let id = editing else { return nil }
        switch field {
        case .cwd where kept.cwd:
            return "Kept as it is, because the form cannot show a folder name that holds a line break. Change it with jugi edit \(id) --cwd."
        case .env where !kept.variables.isEmpty:
            let names = kept.variables.keys.sorted()
            let one = names.count == 1
            return "\(names.joined(separator: ", ")) \(one ? "is" : "are") kept as \(one ? "it is" : "they are"), because the form cannot show a value with a line break. Change \(one ? "it" : "them") with jugi edit \(id) --env or --unset-env."
        case .extraArgs where kept.extraArgs:
            return "Kept as they are, because the form cannot show a blank argument or one with a line break. Change them with jugi edit \(id) --extra-arg or --clear-extra-args."
        default:
            return nil
        }
    }

    private struct Opened: Equatable, Sendable {
        let job: Job
        let fields: Fields
    }

    private struct Fields: Equatable, Sendable {
        let name: String
        let agent: Agent
        let model: String
        let effort: String
        let chosenSchedule: String
        let cwd: String
        let prompt: String
        let command: String
        let precheck: String
        let timeoutMinutes: String
        let catchUpMinutes: String
        let historyDays: String
        let logDays: String
        let permission: String
        let env: String
        let extraArgs: String
    }
}

public struct FormError: Error, Equatable, Sendable {
    public enum Field: String, Sendable {
        case id
        case name
        case schedule
        case cwd
        case prompt
        case command
        case timeoutMinutes
        case catchUpMinutes
        case historyDays
        case logDays
        case env
        case extraArgs
    }

    public let field: Field?
    public let message: String

    init(_ field: Field?, _ message: String) {
        self.field = field
        self.message = message
    }

    /// The message to show under `field`. The preview line under the schedule reads the schedule as it is typed and
    /// shows every problem a save finds in it, so the form does not say those twice.
    public func message(under field: Field) -> String? {
        field == self.field && field != .schedule ? message : nil
    }

    init(_ error: any Error) {
        switch error {
        case let error as FormError:
            self = error
        case let error as CronError:
            self.init(.schedule, error.description)
        case let error as JugiError:
            // The store's own words for these name a command or a key of job.json.
            switch error {
            case .invalidSetting(let name, let problem):
                self.init(Field(rawValue: name), problem)
            case .scheduleNeverFires, .invalidTimeOfDay:
                self.init(.schedule, error.description)
            case .emptyPrompt:
                self.init(.prompt, error.description)
            case .emptyCommand:
                self.init(.command, error.description)
            case .invalidJobID(let id):
                self.init(
                    .id,
                    "'\(id)' cannot be an ID. An ID holds lowercase letters a to z, digits, and hyphens, starts with a letter or digit, and has at most 63 characters, such as daily-report."
                )
            case .jobExists(let id):
                self.init(.id, "Another job already has the ID \(id). Type another ID.")
            case .jobNotFound(let id):
                self.init(nil, "The job \(id) was removed while the form was open, so there is nothing to save.")
            default:
                self.init(nil, error.description)
            }
        default:
            self.init(nil, String(describing: error))
        }
    }
}
