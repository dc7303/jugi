import Foundation
import JugiCore
import JugiMenuCore
import Testing

private let now = utc("2026-12-09T08:00:00Z")
private let utcCalendar = calendar("UTC")

private func everySetting(cwd: String) -> JobSettings {
    var settings = JobSettings(name: "Daily report", schedule: try! CronSchedule("*/15 9-17 * * 1-5"), cwd: cwd)
    settings.model = "haiku"
    settings.effort = "low"
    settings.env = ["GH_CONFIG_DIR": "/tmp/gh", "API_URL": "https://example.com/?a=b"]
    settings.permission = "plan"
    settings.extraArgs = ["--allowedTools", "Bash(gh api user:*)"]
    settings.precheck = "gh auth status"
    settings.timeoutMinutes = 15
    settings.catchUpMinutes = 90
    settings.historyDays = 7
    settings.logDays = 3
    return settings
}

private func job(_ settings: JobSettings) -> Job {
    Job(id: try! JobID("daily-report"), enabled: true, armedAt: now, settings: settings)
}

@Test func aJobFillsEveryFieldOfTheForm() throws {
    let form = JobForm(job: job(everySetting(cwd: "/work")), prompt: "Summarize yesterday.")
    #expect(form.editing == (try JobID("daily-report")))
    #expect(form.id == "daily-report")
    #expect(form.name == "Daily report")
    #expect(form.agent == .claude)
    #expect(form.model == "haiku")
    #expect(form.effort == "low")
    #expect(form.repeats == .custom)
    #expect(form.cron == "*/15 9-17 * * 1-5")
    #expect(form.cwd == "/work")
    #expect(form.prompt == "Summarize yesterday.")
    #expect(form.precheck == "gh auth status")
    #expect(form.timeoutMinutes == "15")
    #expect(form.catchUpMinutes == "90")
    #expect(form.historyDays == "7")
    #expect(form.logDays == "3")
    #expect(form.permission == "plan")
    #expect(form.env == "API_URL=https://example.com/?a=b\nGH_CONFIG_DIR=/tmp/gh")
    #expect(form.extraArgs == "--allowedTools\nBash(gh api user:*)")
}

@Test func settingsLeftAtTheAgentsDefaultAreEmptyFields() {
    let form = JobForm(job: job(JobSettings(name: "Daily report", schedule: .hourly, cwd: "/work")), prompt: "Summarize.")
    #expect([form.model, form.effort, form.permission, form.precheck, form.env, form.extraArgs] == ["", "", "", "", "", ""])
    #expect([form.timeoutMinutes, form.catchUpMinutes, form.historyDays, form.logDays] == ["60", "720", "30", "7"])
}

@Test func aNewFormRunsEveryDayAt0900WithTheDefaultsOfJugiAdd() {
    let form = JobForm()
    #expect(form.editing == nil)
    #expect(form.agent == .claude)
    #expect(form.repeats == .daily)
    #expect(form.time == "09:00")
    #expect([form.id, form.name, form.model, form.effort, form.cwd, form.prompt, form.precheck, form.permission, form.env, form.extraArgs]
        .allSatisfy { $0.isEmpty })
    #expect([form.timeoutMinutes, form.catchUpMinutes, form.historyDays, form.logDays] == ["60", "720", "30", "7"])
    #expect(form.preview(now: now, calendar: utcCalendar) == .nextRun("Next run today 09:00"))
}

struct PresetCase: CustomTestStringConvertible, Sendable {
    let expression: String
    let repeats: JobForm.Repeats
    var time: String?

    var testDescription: String { "\(expression) opens as \(repeats.title)" }
}

private let presetCases: [PresetCase] = [
    PresetCase(expression: "0 * * * *", repeats: .hourly),
    PresetCase(expression: "30 9 * * *", repeats: .daily, time: "09:30"),
    PresetCase(expression: "00 08 * * 0-7", repeats: .daily, time: "08:00"),
    PresetCase(expression: "5 7 * * 1-5", repeats: .weekdays, time: "07:05"),
    PresetCase(expression: "0 18 * * 1,2,3,4,5", repeats: .weekdays, time: "18:00"),
    PresetCase(expression: "15 * * * *", repeats: .custom),
    PresetCase(expression: "*/15 9-17 * * 1-5", repeats: .custom),
    PresetCase(expression: "0 9 * * 1-3", repeats: .custom),
    PresetCase(expression: "0 9,17 * * *", repeats: .custom),
    PresetCase(expression: "0 9 1 * *", repeats: .custom),
]

@Test(arguments: presetCases)
func aScheduleOpensAsThePresetThatFiresAtTheSameTimes(_ test: PresetCase) throws {
    let form = JobForm(job: job(JobSettings(name: "Daily report", schedule: try CronSchedule(test.expression), cwd: "/work")), prompt: "Do it.")
    #expect(form.repeats == test.repeats)
    if let time = test.time { #expect(form.time == time) }
    #expect(form.cron == (try CronSchedule(test.expression)).expression)
}

struct SavedScheduleCase: CustomTestStringConvertible, Sendable {
    let repeats: JobForm.Repeats
    var time = "09:00"
    var cron = ""
    let stored: String

    var testDescription: String { "\(repeats.title) is stored as \(stored)" }
}

private let savedScheduleCases: [SavedScheduleCase] = [
    SavedScheduleCase(repeats: .hourly, stored: "0 * * * *"),
    SavedScheduleCase(repeats: .daily, time: "09:30", stored: "30 9 * * *"),
    SavedScheduleCase(repeats: .daily, time: " 7:05 ", stored: "5 7 * * *"),
    SavedScheduleCase(repeats: .weekdays, time: "07:05", stored: "5 7 * * 1-5"),
    SavedScheduleCase(repeats: .custom, cron: "*/15  9-17 * * 1-5", stored: "*/15 9-17 * * 1-5"),
]

@Test(arguments: savedScheduleCases)
func eachPresetSavesTheScheduleOfJugiAddAndOpensAsItself(_ test: SavedScheduleCase) throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        var form = JobForm()
        form.name = "Daily report"
        form.cwd = folder.path
        form.prompt = "Do it."
        form.repeats = test.repeats
        form.time = test.time
        if test.repeats == .custom { form.cron = test.cron }
        let saved = try form.save(to: store, now: now, calendar: utcCalendar)
        #expect(try store.loadJob(saved.id).settings.schedule.expression == test.stored)
        #expect(JobForm(job: saved, prompt: "Do it.").repeats == test.repeats)
    }
}

@Test func switchingToCustomStartsFromTheSchedulePickedBefore() {
    var form = JobForm()
    form.time = "10:30"
    form.repeats = .weekdays
    form.repeats = .custom
    #expect(form.cron == "30 10 * * 1-5")
}

struct PreviewCase: CustomTestStringConvertible, Sendable {
    let name: String
    let repeats: JobForm.Repeats
    var time = "09:00"
    var cron = ""
    let expected: JobForm.Preview

    var testDescription: String { name }
}

private func parserMessage(_ expression: String) -> String {
    do {
        _ = try CronSchedule(expression)
        return "parsed"
    } catch {
        return "\(error)"
    }
}

private let previewCases: [PreviewCase] = [
    PreviewCase(name: "every day later today", repeats: .daily, time: "10:00", expected: .nextRun("Next run today 10:00")),
    PreviewCase(name: "every hour", repeats: .hourly, expected: .nextRun("Next run today 09:00")),
    PreviewCase(name: "weekdays earlier in the day", repeats: .weekdays, time: "07:00", expected: .nextRun("Next run tomorrow 07:00")),
    PreviewCase(name: "custom on Sundays", repeats: .custom, cron: "0 9 * * 0", expected: .nextRun("Next run Sun 09:00")),
    PreviewCase(name: "a time that is not a time of day", repeats: .daily, time: "25:00",
                expected: .problem(JugiError.invalidTimeOfDay("25:00").description)),
    PreviewCase(name: "a cron expression with four fields", repeats: .custom, cron: "0 9 * *", expected: .problem(parserMessage("0 9 * *"))),
    PreviewCase(name: "a cron expression with a value out of range", repeats: .custom, cron: "0 24 * * *",
                expected: .problem(parserMessage("0 24 * * *"))),
    PreviewCase(name: "a schedule that never fires", repeats: .custom, cron: "0 0 30 2 *",
                expected: .problem(JugiError.scheduleNeverFires("0 0 30 2 *").description)),
]

@Test(arguments: previewCases)
func theFormShowsTheNextRunOrWhyThereIsNone(_ test: PreviewCase) {
    var form = JobForm()
    form.repeats = test.repeats
    form.time = test.time
    form.cron = test.cron
    #expect(form.preview(now: now, calendar: utcCalendar) == test.expected)
}

struct SaveErrorCase: CustomTestStringConvertible, Sendable {
    let name: String
    let change: @Sendable (inout JobForm, URL) -> Void
    let field: FormError.Field
    var message: String?

    var testDescription: String { name }
}

private let saveErrorCases: [SaveErrorCase] = [
    SaveErrorCase(name: "a cron expression the parser refuses", change: { form, _ in form.repeats = .custom; form.cron = "61 * * * *" }, field: .schedule),
    SaveErrorCase(name: "a time that is not a time of day", change: { form, _ in form.time = "9am" }, field: .schedule),
    SaveErrorCase(name: "a schedule that never fires", change: { form, _ in form.repeats = .custom; form.cron = "0 0 30 2 *" }, field: .schedule),
    SaveErrorCase(name: "an empty prompt", change: { form, _ in form.prompt = " \n" }, field: .prompt),
    SaveErrorCase(name: "an empty command", change: { form, _ in form.agent = .command; form.command = " \n" }, field: .command,
                  message: "The command is empty. Give the job a command."),
    SaveErrorCase(name: "an environment line without =", change: { form, _ in form.env = "A=1\nGH_CONFIG_DIR" }, field: .env),
    SaveErrorCase(name: "an environment name the store refuses", change: { form, _ in form.env = "1PASSWORD=x" }, field: .env),
    SaveErrorCase(name: "a time limit of 0", change: { form, _ in form.timeoutMinutes = "0" }, field: .timeoutMinutes,
                  message: "Time limit must be at least 1 minute, but it is 0."),
    SaveErrorCase(name: "a time limit that is not a number", change: { form, _ in form.timeoutMinutes = "an hour" }, field: .timeoutMinutes,
                  message: "Time limit needs a whole number of minutes, but it is 'an hour'."),
    SaveErrorCase(name: "a catch-up window below 1", change: { form, _ in form.catchUpMinutes = "-5" }, field: .catchUpMinutes,
                  message: "Catch-up window must be at least 1 minute, but it is -5."),
    SaveErrorCase(name: "no days of history", change: { form, _ in form.historyDays = "0" }, field: .historyDays,
                  message: "Keep history must be at least 1 day, but it is 0."),
    SaveErrorCase(name: "days of history that are not whole", change: { form, _ in form.historyDays = "1.5" }, field: .historyDays),
    SaveErrorCase(name: "no days of logs", change: { form, _ in form.logDays = "0" }, field: .logDays,
                  message: "Keep logs must be at least 1 day, but it is 0."),
    SaveErrorCase(name: "days of logs that are not whole", change: { form, _ in form.logDays = "1.5" }, field: .logDays,
                  message: "Keep logs needs a whole number of days, but it is '1.5'."),
    SaveErrorCase(name: "an empty working folder", change: { form, _ in form.cwd = "  " }, field: .cwd),
    SaveErrorCase(name: "a working folder that does not exist", change: { form, folder in form.cwd = folder.appending(path: "missing").path }, field: .cwd),
    SaveErrorCase(name: "a working folder that is not absolute", change: { form, _ in form.cwd = "projects/report" }, field: .cwd),
    SaveErrorCase(name: "an id that is not valid", change: { form, _ in form.id = "Daily Report" }, field: .id,
                  message: "'Daily Report' cannot be an ID. An ID holds lowercase letters a to z, digits, and hyphens, starts with a letter or digit, and has at most 63 characters, such as daily-report."),
    SaveErrorCase(name: "a name without letters a to z, which gives no id", change: { form, _ in form.name = "주간 보고" }, field: .id,
                  message: "Type an ID for the job, such as daily-report. An ID holds lowercase letters a to z, digits, and hyphens, so the form makes one only from a name that has them."),
    SaveErrorCase(name: "no name and no id", change: { form, _ in form.name = "" }, field: .name, message: "The name is empty. Give the job a name."),
    SaveErrorCase(name: "a blank name and a typed id", change: { form, _ in form.name = "  "; form.id = "report" }, field: .name),
    SaveErrorCase(name: "an id that is taken", change: { form, _ in form.id = "existing" }, field: .id,
                  message: "Another job already has the ID existing. Type another ID."),
]

/// The keys of job.json that are not plain words, and the commands of jugi.
private let wordsOfTheFiles = ["timeoutMinutes", "catchUpMinutes", "historyDays", "logDays", "extraArgs", "cwd", "armedAt", "job id"]
    + ["add", "edit", "rm", "list", "run", "runs", "show", "logs", "open", "pause", "resume", "scheduler"].map { "jugi \($0) " }

@Test(arguments: saveErrorCases)
func aSaveTheRulesRefuseSaysWhichFieldIsWrongAndAddsNothing(_ test: SaveErrorCase) throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        _ = try store.addJob(try JobID("existing"), settings: JobSettings(schedule: .hourly, cwd: folder.path), prompt: "Do it.", now: now, calendar: utcCalendar)
        var form = JobForm()
        form.name = "Daily report"
        form.cwd = folder.path
        form.prompt = "Summarize yesterday."
        test.change(&form, folder)

        let error = #expect(throws: FormError.self) { try form.save(to: store, now: now, calendar: utcCalendar) }
        #expect(error?.field == test.field)
        #expect(error?.message.isEmpty == false)
        if let message = test.message { #expect(error?.message == message) }
        for word in wordsOfTheFiles { #expect(error?.message.contains(word) == false, "\(word)") }
        #expect(try store.jobIDs().map(\.rawValue) == ["existing"])
    }
}

@Test func aBlankNameInTheEditFormIsReportedUnderNameAndChangesNothing() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let id = try JobID("daily-report")
        let added = try store.addJob(id, settings: everySetting(cwd: folder.path), prompt: "Do it.", now: now, calendar: utcCalendar)
        var form = JobForm(job: added, prompt: "Do it.")
        form.name = " "
        let error = #expect(throws: FormError.self) { try form.save(to: store, now: now, calendar: utcCalendar) }
        #expect(error?.field == .name)
        #expect(error?.message == "The name is empty. Give the job a name.")
        #expect(try store.loadJob(id) == added)
    }
}

/// A job with values the form shows in a way that reads back differently, or cannot show at all.
private func awkwardSettings(cwd: String) throws -> JobSettings {
    var settings = everySetting(cwd: cwd)
    settings.schedule = try CronSchedule("0 9 * * 1,2,3,4,5")
    settings.env = ["NOTE": "line one\nline two", "GH_CONFIG_DIR": "/tmp/gh"]
    settings.extraArgs = ["--append-system-prompt", ""]
    return settings
}

@Test func anEditKeepsEveryFieldThePersonDidNotChangeExactly() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let work = folder.appending(component: "work ", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let id = try JobID("daily-report")
        let added = try store.addJob(id, settings: awkwardSettings(cwd: work.path), prompt: "Do it.", now: now, calendar: utcCalendar)
        var form = JobForm(job: added, prompt: "Do it.")
        #expect(form.repeats == .weekdays)
        form.name = "Morning report"
        form.repeats = .custom
        form.repeats = .weekdays

        _ = try form.save(to: store, now: now.addingTimeInterval(3600), calendar: utcCalendar)
        var expected = added
        expected.settings.name = "Morning report"
        #expect(try store.loadJob(id) == expected)
        #expect(try store.loadJob(id).settings.schedule.expression == "0 9 * * 1,2,3,4,5")
    }
}

@Test func anEditThatChangesNothingWritesNothing() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let id = try JobID("daily-report")
        let added = try store.addJob(id, settings: awkwardSettings(cwd: folder.path), prompt: "Do it.", now: now, calendar: utcCalendar)
        let files = ["job.json", "prompt.md"].map { store.home.appending(path: "jobs/daily-report/\($0)").path }
        func stamps() throws -> [String] {
            try files.map { path in
                let attributes = try FileManager.default.attributesOfItem(atPath: path)
                return "\(attributes[.systemFileNumber] ?? "") \(attributes[.modificationDate] ?? "")"
            }
        }
        let before = try stamps()
        var form = JobForm(job: added, prompt: "Do it.")
        form.timeoutMinutes = "30"
        form.timeoutMinutes = "15"
        #expect(try form.save(to: store, now: now.addingTimeInterval(3600), calendar: utcCalendar) == added)
        #expect(try stamps() == before)
    }
}

@Test func valuesTheFormCannotShowAreKeptAndMarkedAsOnesToChangeWithJugiEdit() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let id = try JobID("daily-report")
        let work = folder.appending(component: "work\nfolder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let added = try store.addJob(id, settings: awkwardSettings(cwd: work.path), prompt: "Do it.", now: now, calendar: utcCalendar)
        var form = JobForm(job: added, prompt: "Do it.")
        #expect(form.env == "GH_CONFIG_DIR=/tmp/gh")
        #expect(form.kept.cwd)
        #expect(form.kept.variables == ["NOTE": "line one\nline two"])
        #expect(form.kept.extraArgs)
        for field in [FormError.Field.cwd, .env, .extraArgs] {
            #expect(form.keptNote(field)?.contains("jugi edit daily-report") == true, "\(field)")
        }
        #expect(form.keptNote(.env)?.hasPrefix("NOTE is kept as it is") == true)
        #expect(form.keptNote(.name) == nil)

        form.env = "GH_CONFIG_DIR=/tmp/other\nAPI_URL=https://example.com"
        _ = try form.save(to: store, now: now, calendar: utcCalendar)
        var expected = added.settings
        expected.env = ["NOTE": "line one\nline two", "GH_CONFIG_DIR": "/tmp/other", "API_URL": "https://example.com"]
        #expect(try store.loadJob(id).settings == expected)
    }
}

@Test(arguments: [(JobForm.Repeats.custom, "61 * * * *"), (.daily, "9am"), (.custom, "0 0 30 2 *")])
func aScheduleProblemIsSaidOnceByThePreviewAndNotAgainBySave(repeats: JobForm.Repeats, text: String) throws {
    try withTemporaryFolder { folder in
        var form = JobForm()
        form.name = "Daily report"
        form.cwd = folder.path
        form.prompt = "Do it."
        form.repeats = repeats
        if repeats == .custom { form.cron = text } else { form.time = text }
        let error = try #require(throws: FormError.self) {
            try form.save(to: Store(home: folder.appending(component: "home")), now: now, calendar: utcCalendar)
        }
        #expect(error.field == .schedule)
        #expect(form.preview(now: now, calendar: utcCalendar) == .problem(error.message))
        #expect(error.message(under: .schedule) == nil)
    }
}

@Test func aWorkingFolderThatStartsOrEndsWithASpaceIsKeptAsTyped() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let work = folder.appending(component: " work ", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var form = JobForm()
        form.name = "Daily report"
        form.prompt = "Summarize."
        form.cwd = work.path + "\n"

        let added = try form.save(to: store, now: now, calendar: utcCalendar)
        #expect(added.settings.cwd == work.path)
        let edit = JobForm(job: added, prompt: "Summarize.")
        #expect(edit.cwd == work.path)
        #expect(!edit.kept.cwd)
    }
}

@Test func anEmptyWorkingFolderAsksForOne() {
    var form = JobForm()
    form.name = "Daily report"
    form.prompt = "Summarize."
    let error = #expect(throws: FormError.self) {
        try form.save(to: Store(home: URL(filePath: "/nonexistent")), now: now, calendar: utcCalendar)
    }
    #expect(error?.field == .cwd)
    #expect(error?.message == "Choose the folder the job runs in.")
}

@Test func aLeadingTildeInTheWorkingFolderIsTheHomeFolder() {
    let missing = "jugi-menu-tests-missing-\(UUID().uuidString)"
    var form = JobForm()
    form.name = "Daily report"
    form.prompt = "Summarize."
    form.cwd = "~/\(missing)"
    let error = #expect(throws: FormError.self) {
        try form.save(to: Store(home: URL(filePath: "/nonexistent")), now: now, calendar: utcCalendar)
    }
    #expect(error?.field == .cwd)
    #expect(error?.message.contains(FileManager.default.homeDirectoryForCurrentUser.appending(path: missing).path) == true)
}

@Test func theFormWritesAWorkingFolderAsJugiAddDoes() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        var form = JobForm()
        form.name = "Daily report"
        form.prompt = "Summarize."
        form.cwd = "/private/tmp/"
        let added = try form.save(to: store, now: now, calendar: utcCalendar)
        #expect(added.settings.cwd == "/tmp")
    }
}

@Test func aRelativeWorkingFolderStaysRelativeSoSavingRefusesIt() {
    var form = JobForm()
    form.name = "Daily report"
    form.prompt = "Summarize."
    form.cwd = "notes"
    let error = #expect(throws: FormError.self) {
        try form.save(to: Store(home: URL(filePath: "/nonexistent")), now: now, calendar: utcCalendar)
    }
    #expect(error?.field == .cwd)
    #expect(error?.message == "The working folder 'notes' is not an absolute path.")
}

@Test func savingANewJobAddsItWithEveryField() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        var form = JobForm()
        form.name = "Daily report"
        form.model = "haiku"
        form.effort = "low"
        form.repeats = .custom
        form.cron = "*/15 9-17 * * 1-5"
        form.cwd = folder.path
        form.prompt = "Summarize yesterday.\n"
        form.precheck = "gh auth status"
        form.timeoutMinutes = "15"
        form.catchUpMinutes = "90"
        form.historyDays = "7"
        form.logDays = "3"
        form.permission = "plan"
        form.env = "GH_CONFIG_DIR=/tmp/gh\n\n  \nAPI_URL=https://example.com/?a=b\n"
        form.extraArgs = "--allowedTools\n\n \nBash(gh api user:*)\n"

        let saved = try form.save(to: store, now: now, calendar: utcCalendar)
        let id = try JobID("daily-report")
        #expect(saved.id == id)
        let job = try store.loadJob(id)
        #expect(job.settings == everySetting(cwd: folder.path))
        #expect(job.enabled)
        #expect(job.armedAt == now)
        #expect(try store.loadPrompt(id) == "Summarize yesterday.\n")
    }
}

@Test func savingAnEditReplacesEverySettingAndThePrompt() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let id = try JobID("daily-report")
        let added = try store.addJob(id, settings: everySetting(cwd: folder.path), prompt: "Summarize yesterday.", now: now, calendar: utcCalendar)
        var form = JobForm(job: added, prompt: "Summarize yesterday.")
        form.name = "Morning report"
        form.repeats = .daily
        form.time = "10:00"
        form.model = ""
        form.effort = "high"
        form.precheck = ""
        form.permission = ""
        form.env = "GH_CONFIG_DIR=/tmp/other"
        form.extraArgs = ""
        form.timeoutMinutes = "30"
        form.logDays = "14"
        form.prompt = "Summarize this morning."

        let later = now.addingTimeInterval(3600)
        let saved = try form.save(to: store, now: later, calendar: utcCalendar)
        var expected = JobSettings(name: "Morning report", schedule: .daily(at: try TimeOfDay(parsing: "10:00")), cwd: folder.path)
        expected.effort = "high"
        expected.env = ["GH_CONFIG_DIR": "/tmp/other"]
        expected.timeoutMinutes = 30
        expected.catchUpMinutes = 90
        expected.historyDays = 7
        expected.logDays = 14
        #expect(saved.id == id)
        #expect(try store.loadJob(id).settings == expected)
        #expect(try store.loadJob(id).armedAt == later)
        #expect(try store.loadPrompt(id) == "Summarize this morning.")
        #expect(try store.jobIDs() == [id])
    }
}

@Test func aNewJobsIDFollowsItsNameUntilThePersonTypesOne() {
    var form = JobForm()
    form.name = "Daily report: GitHub & Linear!"
    #expect(form.id == "daily-report-github-linear")
    form.id = "report"
    form.name = "Weekly digest"
    #expect(form.id == "report")
}

@Test func anEditedJobKeepsItsIDWhenItsNameOrItsIDIsTyped() {
    var form = JobForm(job: job(everySetting(cwd: "/work")), prompt: "Do it.")
    form.name = "Weekly digest"
    #expect(form.id == "daily-report")
    form.id = "weekly-digest"
    #expect(form.id == "daily-report")
}

@Test(arguments: [
    ("Daily report", "daily-report"),
    ("  Weekly  digest  ", "weekly-digest"),
    ("PR #42 review", "pr-42-review"),
    ("주기 report", "report"),
    ("주기", ""),
    (String(repeating: "a", count: 70), String(repeating: "a", count: 63)),
    (String(repeating: "a", count: 62) + " b", String(repeating: "a", count: 62)),
])
func theIDFromAName(name: String, id: String) {
    #expect(JobForm.id(fromName: name) == id)
}

@Test func effortAndPermissionOfferTheDefaultAndWhatTheAgentKnowsAndKeepTheJobsOwnValue() throws {
    let adapter = try #require(Agent.claude.adapter)
    var form = JobForm()
    #expect(form.effortChoices == [""] + adapter.knownEfforts)
    #expect(form.permissionChoices == [""] + adapter.knownPermissions)
    form.effort = "turbo"
    form.permission = "yolo"
    #expect(form.effortChoices == [""] + adapter.knownEfforts + ["turbo"])
    #expect(form.permissionChoices == [""] + adapter.knownPermissions + ["yolo"])
}

private func commandSettings(cwd: String) -> JobSettings {
    var settings = JobSettings(name: "Cost report", schedule: .daily(at: try! TimeOfDay(parsing: "07:00")), cwd: cwd)
    settings.agent = .command
    settings.env = ["AWS_PROFILE": "reports"]
    settings.precheck = "aws sts get-caller-identity"
    return settings
}

@Test func aNewFormOffersTheAgentsAndTheCommandAndAnEditOffersOnlyTheKindOfItsJob() {
    #expect(JobForm().agentChoices == [.claude, .codex, .command])
    #expect(JobForm(job: job(everySetting(cwd: "/work")), prompt: "Summarize.").agentChoices == [.claude, .codex])
    #expect(JobForm(job: job(commandSettings(cwd: "/work")), prompt: "./report.sh").agentChoices == [.command])
}

@Test func aCommandJobFillsTheCommandAndLeavesThePromptEmpty() {
    let form = JobForm(job: job(commandSettings(cwd: "/work")), prompt: "./report.sh --post\n")
    #expect(form.agent == .command)
    #expect(!form.runsAgent)
    #expect(form.command == "./report.sh --post\n")
    #expect(form.prompt == "")
    #expect(form.precheck == "aws sts get-caller-identity")
    #expect(form.env == "AWS_PROFILE=reports")
    #expect([form.model, form.effort, form.permission, form.extraArgs] == ["", "", "", ""])
}

@Test func savingANewCommandJobWritesItsCommandAndNoSettingOfAnAgent() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        var form = JobForm()
        form.name = "Cost report"
        form.time = "07:00"
        form.cwd = folder.path
        // Typed while an agent was chosen, and hidden once the command was.
        form.model = "haiku"
        form.effort = "low"
        form.permission = "plan"
        form.extraArgs = "--verbose"
        form.prompt = "Summarize yesterday."
        form.agent = .command
        #expect(!form.runsAgent)
        form.command = "./report.sh --post\n"
        form.precheck = "aws sts get-caller-identity"
        form.env = "AWS_PROFILE=reports"

        let saved = try form.save(to: store, now: now, calendar: utcCalendar)
        #expect(saved.id == (try JobID("cost-report")))
        #expect(try store.loadJob(saved.id).settings == commandSettings(cwd: folder.path))
        #expect(try store.loadPrompt(saved.id) == "./report.sh --post\n")
    }
}

@Test func savingAnEditOfACommandJobReplacesItsCommandAndKeepsTheRest() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let id = try JobID("cost-report")
        let added = try store.addJob(id, settings: commandSettings(cwd: folder.path), prompt: "./report.sh", now: now, calendar: utcCalendar)
        var form = JobForm(job: added, prompt: "./report.sh")
        form.command = "./report.sh --post"

        _ = try form.save(to: store, now: now.addingTimeInterval(60), calendar: utcCalendar)
        #expect(try store.loadJob(id) == added)
        #expect(try store.loadPrompt(id) == "./report.sh --post")
    }
}

private let headings = [Heading(id: HeadingID("sre")!, name: "SRE"), Heading(id: HeadingID("cost")!, name: "Cost")]

@Test func aNewFormOffersTheHeadingsWithTheOneItOpenedUnderChosen() {
    let form = JobForm(headings: headings, under: HeadingID("cost"))
    #expect(form.headings == headings)
    #expect(form.heading == HeadingID("cost"))
    #expect(JobForm(headings: headings).heading == nil)
    #expect(JobForm(headings: headings, under: HeadingID("deleted")).heading == nil)
    #expect(JobForm().headings.isEmpty)
}

@Test func theFormOfAJobOffersNoHeadings() {
    let form = JobForm(job: job(everySetting(cwd: "/work")), prompt: "Summarize yesterday.")
    #expect(form.headings.isEmpty)
    #expect(form.heading == nil)
}

@Test(arguments: [nil, "cost"])
func savingANewJobAsksForTheChosenHeading(_ heading: String?) throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        var form = JobForm(headings: headings, under: heading.flatMap(HeadingID.init))
        form.name = "Daily report"
        form.cwd = folder.path
        form.prompt = "Summarize yesterday."

        let saved = try form.save(to: store, now: now, calendar: utcCalendar)
        #expect(store.requestedHeading(of: saved.id) == heading.flatMap(HeadingID.init))
    }
}
