import Foundation
@testable import JugiCore
import Testing

/// A folder name that a shell splits, ends a quote in, expands, or reads in another alphabet unless it is quoted.
let awkwardName = "it's my $HOME 주기"

/// The words that a person who pastes `command` into a shell passes to its program. sh, bash, zsh, and zsh with its
/// option MAGIC_EQUAL_SUBST each read it with a stand-in program in front that prints the words, and each must read
/// the same words.
func pastedWords(_ command: String) throws -> [String] {
    let shells = [
        ["/bin/sh", "-c", "printf '%s\\0' \(command)"],
        ["/bin/bash", "--norc", "--noprofile", "-c", "printf '%s\\0' \(command)"],
        ["/bin/zsh", "-f", "-c", "print -rN -- \(command)"],
        ["/bin/zsh", "-f", "-o", "magic_equal_subst", "-c", "print -rN -- \(command)"],
    ]
    var read: [[String]] = []
    for shell in shells {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell[0])
        process.arguments = Array(shell.dropFirst())
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("\(shell.prefix(2).joined(separator: " ")) cannot read \(command)") }
        read.append(printed.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) })
    }
    guard read.allSatisfy({ $0 == read[0] }) else { throw Failure("The shells read \(command) as \(read).") }
    return read[0]
}

/// The command in `text` that follows `start`, up to the first `end` after it, or without one up to the full stop that
/// ends the text.
func command(after start: String, upTo end: String? = nil, in text: String) throws -> String {
    guard let from = text.range(of: start)?.upperBound else { throw Failure("\(text) does not say \(start)") }
    guard let end else {
        guard text.hasSuffix(".") else { throw Failure("\(text) does not end with a full stop") }
        return String(text[from..<text.index(before: text.endIndex)])
    }
    guard let to = text.range(of: end, range: from..<text.endIndex)?.lowerBound else { throw Failure("\(text) does not say \(end)") }
    return String(text[from..<to])
}

/// The commands in `text` that a person runs to follow it, in the order that the text gives them, as a shell passes
/// their words: each `jugi pause`, `jugi resume`, `jugi rm`, `rm`, and `mv` after "run" or "with". A command ends
/// before " first", " again", a comma, or the full stop that ends its sentence, outside single quotes.
func printedCommands(in text: String) throws -> [[String]] {
    let starts = ["jugi pause ", "jugi resume ", "jugi rm ", "rm ", "mv "]
    var commands: [[String]] = []
    var at = text.startIndex
    while at < text.endIndex {
        let before = text[..<at]
        guard ["Run ", "run ", "with "].contains(where: { before.hasSuffix($0) }), let start = starts.first(where: { text[at...].hasPrefix($0) }) else {
            at = text.index(after: at)
            continue
        }
        var end = text.index(at, offsetBy: start.count)
        var quoted = false
        while end < text.endIndex {
            let rest = text[end...]
            if !quoted {
                if [" first", " again", ","].contains(where: { rest.hasPrefix($0) }) || rest.first == "." && [nil, " "].contains(rest.dropFirst().first) { break }
                // A backslash outside quotes takes the character after it as it is, as in 'it'\''s'.
                if rest.first == "\\" {
                    end = text.index(end, offsetBy: 2)
                    continue
                }
            }
            if rest.first == "'" { quoted.toggle() }
            end = text.index(after: end)
        }
        commands.append(try pastedWords(String(text[at..<end])))
        at = end
    }
    return commands
}

@Test(arguments: [
    "daily-report", "/Users/someone/.jugi/runs/daily-report", "", "with a space", "it's", "$HOME", "주기 홈", "=ls", "x==ls",
    "--option=a:=ls", "~", "~/notes", "*", "!!", "a\tb", "line\nbreak", "-", "--x=y", "a,b@c%d+e", "#notes", awkwardName,
])
func aQuotedArgumentReadsBackAsItIsInEveryShell(_ argument: String) throws {
    #expect(try pastedWords(shellQuoted(argument)) == [argument])
    #expect(try pastedWords(shellCommand(["rm", "-r", argument, argument])) == ["rm", "-r", argument, argument])
}

/// bash and zsh expand `!` in a line pasted at their prompt, which `pastedWords` does not show.
@Test(arguments: ["!!", "notes!", "a!b"])
func anArgumentWithAnExclamationMarkIsQuoted(_ argument: String) {
    #expect(shellQuoted(argument) == "'\(argument)'")
}

/// A path or name that a shell reads as it is stays as it is, so that most commands read as typed.
@Test func anArgumentThatNeedsNoQuotesHasNone() {
    #expect(shellQuoted("/Users/someone/.jugi/runs/daily-report") == "/Users/someone/.jugi/runs/daily-report")
    #expect(shellCommand(["chmod", "u+rwx", "/srv/jugi/scheduler"]) == "chmod u+rwx /srv/jugi/scheduler")
}

/// The commands that jugi rm gives for a job with a link on the way to its folders name the home's folders as they are.
@Test(arguments: ["runs/weekly-digest", "runs"])
func rmNamesTheFoldersOfAnAwkwardHomeAsTheyAre(linked: String) throws {
    try withTemporaryFolder { folder in
        let parent = folder.appending(component: awkwardName, directoryHint: .isDirectory)
        let store = Store(home: parent.appending(component: "home", directoryHint: .isDirectory))
        _ = try store.addJob(
            try JobID("weekly-digest"), settings: JobSettings(schedule: .hourly, cwd: folder.path), prompt: "Summarize.",
            now: utc("2026-12-08T09:00:00Z"), calendar: utcCalendar
        )
        #expect(try store.claimRun(try #require(RunID("20261208T100000Z-s")), of: JobID("weekly-digest")) == .claimed)
        let link = store.home.appending(path: linked)
        let outside = folder.appending(component: "outside")
        try FileManager.default.moveItem(at: link, to: outside)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        let message = try errorText { try store.removeJob(JobID("weekly-digest")) }

        if linked == "runs" {
            #expect(try pastedWords(command(after: "such as with ", in: message)) == [
                "rm", "-r", store.home.appending(path: "jobs/weekly-digest").path, store.home.appending(path: "runs/weekly-digest").path,
            ])
        } else {
            #expect(try printedCommands(in: message) == [["jugi", "pause", "weekly-digest"], ["rm", link.path], ["jugi", "rm", "weekly-digest"]])
        }
    }
}

/// The fix that jugi run and jugi doctor give for a link at runs/ or runs/<job-id>/ of a home whose path a shell would
/// split names the jobs, the link, and the folder that it leads to as they are, in the order that a person runs them.
@Test(arguments: ["runs/daily-report", "runs"])
func theFixForALinkAtTheRunsFoldersOfAnAwkwardHomeNamesEachPathAsItIs(linked: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: physical(folder).appending(component: awkwardName, directoryHint: .isDirectory))
        let store = fixture.store
        _ = try store.addJob(
            try JobID("weekly-digest"), settings: JobSettings(schedule: .hourly, cwd: fixture.work.path), prompt: "Summarize.",
            now: RunFixture.addedAt, calendar: utcCalendar
        )
        #expect(try store.claimRun(try #require(RunID("20261208T100000Z-s")), of: fixture.id) == .claimed)
        let link = store.home.appending(path: linked)
        let outside = fixture.folder.appending(component: "elsewhere \(awkwardName)")
        try FileManager.default.moveItem(at: link, to: outside)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let jobs = linked == "runs" ? ["daily-report", "weekly-digest"] : ["daily-report"]

        let run = try errorText { _ = try fixture.runner().run(fixture.id, trigger: .manual) }
        guard case .cannotCreateRuns(_, _, let doctor)? = store.jobChecks(now: RunFixture.clock, calendar: utcCalendar).attention.first else {
            Issue.record("expected jugi doctor to find the link")
            return
        }

        for text in [run, doctor] {
            #expect(try printedCommands(in: text) == [
                ["jugi", "pause"] + jobs, ["rm", link.path], ["mv", outside.path, link.path], ["jugi", "resume"] + jobs,
            ])
        }
    }
}

/// Both ways that jugi scheduler on finds a scheduler folder that it cannot write to give a chmod of that folder.
@Test(arguments: [false, true])
func schedulerOnNamesAnUnwritableSchedulerFolderOfAnAwkwardHomeAsItIs(lockIsALink: Bool) throws {
    try withTemporaryFolder { folder in
        let machine = try SchedulerMachine(folder.appending(component: awkwardName, directoryHint: .isDirectory))
        _ = try machine.control.turnOn(program: machine.oldProgram)
        let scheduler = machine.store.home.appending(component: "scheduler").path
        let lock = scheduler + "/.lock"
        try FileManager.default.removeItem(atPath: lock)
        if lockIsALink { try FileManager.default.createSymbolicLink(atPath: lock, withDestinationPath: folder.appending(component: "missing").path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: scheduler)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scheduler) }

        let message = try errorText { _ = try machine.control.turnOn(program: machine.program) }

        let end = lockIsALink ? ", delete " : ", then run"
        #expect(try pastedWords(command(after: "such as with ", upTo: end, in: message)) == ["chmod", "u+rwx", scheduler])
    }
}

/// jugi scheduler status, jugi doctor, and the menu bar app name the folder of an awkward home that a chmod fixes as it is.
@Test func everyChmodOfAFolderOfAnAwkwardHomeNamesTheFolderAsItIs() throws {
    try withTemporaryFolder { folder in
        let doctor = try DoctorMachine(folder.appending(component: awkwardName, directoryHint: .isDirectory))
        try doctor.add("locked")
        let home = doctor.machine.store.home
        let scheduler = home.appending(component: "scheduler").path
        let runs = home.appending(component: "runs")
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: runs.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runs.path) }
        let unwritable = SchedulerCheck(
            label: "io.github.dc7303.jugi.tick.c736b643", file: "/Users/someone/Library/LaunchAgents/io.github.dc7303.jugi.tick.c736b643.plist",
            health: .broken([.heartbeatUnwritable(folder: scheduler, problem: "Permission denied")]), launchd: .loaded(lastEnd: nil),
            program: "/opt/example/bin/jugi", heartbeat: nil
        ).findings(store: doctor.machine.store, userHome: folder, now: utc("2026-12-08T10:00:30Z"), calendar: utcCalendar, command: "doctor")

        guard case .cannotCreateRuns(_, _, let problem)? = doctor.doctor().jobs.first else {
            Issue.record("expected the doctor to find that no run folder can be created")
            return
        }
        #expect(try pastedWords(command(after: "Fix it with ", in: problem)) == ["chmod", "u+rwx", runs.path])
        #expect(try pastedWords(command(after: "such as with ", in: try #require(unwritable.first).fix)) == ["chmod", "u+rwx", scheduler])
        let jobs = home.appending(component: "jobs").path
        #expect(try pastedWords(command(after: "such as with ", in: jobsFolderFix(jobs))) == ["chmod", "u+rwx", jobs])
    }
}

/// A login shell whose path a shell would split names it as it is, in how jugi started it and in the check it gives.
@Test(arguments: [false, true])
func aLoginShellAtAnAwkwardPathIsNamedAsItIs(interactiveOnly: Bool) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, shell: interactiveOnly ? """
            case " $* " in *" -i "*) exit 3;; esac
            export PATH=/usr/bin:/bin
            """ : "exit 3")
        let shell = folder.appending(path: "\(awkwardName)/zsh")
        try FileManager.default.createDirectory(at: shell.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.shell, to: shell)
        var runner = try fixture.runner()
        runner.account.shell = shell.path
        guard case .failed(nil, let message)? = try fixture.outcome(of: runner.run(fixture.id, trigger: .manual)) else {
            Issue.record("expected a failed run")
            return
        }

        if interactiveOnly {
            #expect(try pastedWords(command(after: "the PATH of your login shell. ", upTo: " exited with code 3", in: message)) == [shell.path, "-l", "-i"])
            #expect(try pastedWords(command(after: "the environment of ", upTo: ", which skips", in: message)) == [shell.path, "-l"])
        } else {
            #expect(try pastedWords(command(after: "your login shell: ", upTo: " exited with code 3", in: message)) == [shell.path, "-l", "-i"])
            #expect(try pastedWords(command(after: "; ", upTo: " exited with code 3", in: message)) == [shell.path, "-l"])
        }
        #expect(try pastedWords(command(after: "Check that ", upTo: " finishes by itself", in: message)) == [shell.path, "-l", "-i", "-c", "true"])
    }
}

/// A launchctl that fails or does not answer is named with the words that jugi gave it.
@Test func aLaunchctlCommandNamesAnEntryFileOfAnAwkwardUserHomeAsItIs() throws {
    let entry = "/Users/\(awkwardName)/Library/LaunchAgents/io.github.dc7303.jugi.tick.c736b643.plist"
    func words(_ text: String, before end: String) throws -> [String] {
        try pastedWords(String(text[..<(try #require(text.range(of: end))).lowerBound]))
    }
    let failure = LaunchctlError(arguments: ["bootstrap", "gui/501", entry], status: 5, output: "")
    #expect(try words(failure.description, before: " failed with exit code") == ["launchctl", "bootstrap", "gui/501", entry])
    let timeout = LaunchctlTimeout(arguments: ["bootstrap", "gui/501", entry], limit: .seconds(10))
    #expect(try words(timeout.description, before: " did not answer") == ["launchctl", "bootstrap", "gui/501", entry])
}

/// The description of the error that `body` throws.
func errorText(_ body: () throws -> Void) throws -> String {
    do {
        try body()
    } catch {
        return "\(error)"
    }
    throw Failure("expected an error")
}
