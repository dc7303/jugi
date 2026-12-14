import Foundation
import JugiCore
import Testing

private let now = utc("2026-12-08T10:00:00Z")

/// A user home with a jugi home in it, a jugi program, and no files of the real user.
private struct Machine {
    let folder: URL
    var userHome: URL { folder.appending(component: "user", directoryHint: .isDirectory) }
    var store: Store { Store(home: userHome.appending(component: ".jugi", directoryHint: .isDirectory)) }
    var program: URL { folder.appending(path: "bin/jugi") }

    init(_ folder: URL) throws {
        self.folder = folder
        try write("#!/bin/sh\n", to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    func installEntry(program: String? = nil, for store: Store? = nil) throws {
        let store = store ?? self.store
        let entry = LaunchdEntry(home: store.home, userHome: userHome, program: program ?? self.program.path)
        try write(String(decoding: entry.propertyList, as: UTF8.self), to: LaunchdEntry.file(home: store.home, userHome: userHome))
    }

    func health(for store: Store? = nil) -> SchedulerHealth {
        (store ?? self.store).schedulerHealth(userHome: userHome, now: now)
    }
}

@Test func withNoEntryFileTheSchedulerIsOffWhateverTheHeartbeatSays() throws {
    try withTemporaryFolder { folder in
        let machine = try Machine(folder)
        #expect(machine.health() == .off)
        try machine.store.writeHeartbeat(now: now)
        #expect(machine.health() == .off)
    }
}

@Test func anEntryWhoseProgramExistsAndAFreshHeartbeatAreOK() throws {
    try withTemporaryFolder { folder in
        let machine = try Machine(folder)
        try machine.installEntry()
        try machine.store.writeHeartbeat(now: now.addingTimeInterval(-60))
        #expect(machine.health() == .ok)
    }
}

@Test func aProgramThatIsMissingOrCannotRunIsAFault() throws {
    try withTemporaryFolder { folder in
        let machine = try Machine(folder)
        try machine.store.writeHeartbeat(now: now)
        let notExecutable = folder.appending(path: "bin/notes.txt")
        try write("text", to: notExecutable)
        for path in [folder.appending(path: "bin/missing").path, notExecutable.path, folder.appending(path: "bin").path, "bin/jugi"] {
            try machine.installEntry(program: path)
            #expect(machine.health() == .broken([.programMissing(path: path)]), "\(path)")
        }
    }
}

@Test func anEntryFileThatCannotBeReadAsAnEntrySaysWhereAndWhy() throws {
    try withTemporaryFolder { folder in
        let machine = try Machine(folder)
        try machine.store.writeHeartbeat(now: now)
        let file = LaunchdEntry.file(home: machine.store.home, userHome: machine.userHome)
        try write("not a property list", to: file)
        #expect(machine.health() == .broken([.entryUnreadable(path: file.path, problem: "It is not a property list that holds a dictionary.")]))

        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        guard case .broken(let faults) = machine.health(), faults.count == 1,
              case .entryUnreadable(let path, let problem) = faults[0] else {
            Issue.record("expected only entryUnreadable for a folder in place of the entry file, got \(machine.health())")
            return
        }
        #expect(path == file.path)
        #expect(!problem.isEmpty)
    }
}

struct HeartbeatCase: CustomTestStringConvertible, Sendable {
    let name: String
    /// nil for no heartbeat file.
    let content: String?
    let expected: SchedulerHealth

    var testDescription: String { name }
}

private func heartbeat(_ secondsFromNow: Double) -> String { Date.ISO8601FormatStyle().format(now.addingTimeInterval(secondsFromNow)) + "\n" }

private let heartbeatCases: [HeartbeatCase] = [
    HeartbeatCase(name: "no heartbeat", content: nil, expected: .broken([.heartbeatStale(last: nil)])),
    HeartbeatCase(name: "150 seconds old", content: heartbeat(-150), expected: .ok),
    HeartbeatCase(name: "151 seconds old", content: heartbeat(-151), expected: .broken([.heartbeatStale(last: now.addingTimeInterval(-151))])),
    HeartbeatCase(name: "150 seconds ahead", content: heartbeat(150), expected: .ok),
    HeartbeatCase(name: "151 seconds ahead", content: heartbeat(151), expected: .broken([.heartbeatStale(last: now.addingTimeInterval(151))])),
    HeartbeatCase(name: "not a time", content: "garbage\n", expected: .broken([.heartbeatStale(last: nil)])),
    HeartbeatCase(name: "empty", content: "", expected: .broken([.heartbeatStale(last: nil)])),
]

@Test(arguments: heartbeatCases)
func aHeartbeatIsStaleWhenItIsMissingUnreadableOrMoreThan150SecondsFromNow(_ test: HeartbeatCase) throws {
    try withTemporaryFolder { folder in
        let machine = try Machine(folder)
        try machine.installEntry()
        if let content = test.content { try write(content, to: machine.store.home.appending(path: "scheduler/heartbeat")) }
        #expect(machine.health() == test.expected)
    }
}

@Test func bothFaultsAreReportedTogether() throws {
    try withTemporaryFolder { folder in
        let machine = try Machine(folder)
        let missing = folder.appending(path: "bin/missing").path
        try machine.installEntry(program: missing)
        #expect(machine.health() == .broken([.programMissing(path: missing), .heartbeatStale(last: nil)]))
    }
}

/// A tick exits with 1 when it cannot write the heartbeat or list the jobs, and launchd keeps that exit code for jugi
/// scheduler status. The health finds both while the heartbeat is still fresh, as a tick at that moment fails for them.
@Test func theHealthFindsWhatMakesATickFailWhileTheHeartbeatIsStillFresh() throws {
    try withTemporaryFolder { folder in
        let machine = try Machine(folder)
        try machine.installEntry()
        let store = machine.store
        try store.writeHeartbeat(now: now)
        let scheduler = store.home.appending(component: "scheduler"), jobs = store.home.appending(component: "jobs")
        try FileManager.default.createDirectory(at: jobs, withIntermediateDirectories: true)
        func setMode(_ mode: Int, of url: URL) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        try setMode(0o500, of: scheduler)
        try setMode(0o300, of: jobs)
        defer { for url in [scheduler, jobs] { try? setMode(0o700, of: url) } }
        var listing = ""
        do { _ = try store.jobIDs() } catch JugiError.fileSystem(_, let problem) { listing = problem }
        #expect(!listing.isEmpty)

        #expect(machine.health() == .broken([
            .heartbeatUnwritable(folder: scheduler.path, problem: "Permission denied"),
            .jobsUnreadable(folder: jobs.path, problem: listing),
        ]))
        let tick = Tick(store: store, now: now.addingTimeInterval(60), calendar: utcCalendar, program: machine.program.path, environment: [:]) { _ in 0 }
        let report = tick.run { _ in }
        #expect(!report.passed)
        for start in ["Cannot write the heartbeat:", "Cannot list the jobs:"] {
            #expect(report.problems.contains { $0.hasPrefix(start) }, "\(report.problems)")
        }

        for url in [scheduler, jobs] { try setMode(0o700, of: url) }
        #expect(machine.health() == .ok)
    }
}

@Test func theFolderFaultsGiveTheFolderAndTheProblemInJSON() {
    let unwritable = SchedulerFault.heartbeatUnwritable(folder: "/srv/jugi/scheduler", problem: "Permission denied")
    let unreadable = SchedulerFault.jobsUnreadable(folder: "/srv/jugi/jobs", problem: "Not a directory")
    #expect(unwritable.json.serialized(expandedLevels: 0) == #"{"kind": "heartbeatUnwritable", "folder": "/srv/jugi/scheduler", "problem": "Permission denied"}"#)
    #expect(unreadable.json.serialized(expandedLevels: 0) == #"{"kind": "jobsUnreadable", "folder": "/srv/jugi/jobs", "problem": "Not a directory"}"#)
}

@Test func eachHomeIsCheckedAgainstItsOwnEntry() throws {
    try withTemporaryFolder { folder in
        let machine = try Machine(folder)
        let other = Store(home: folder.appending(component: "other-home", directoryHint: .isDirectory))
        try machine.installEntry()
        try machine.store.writeHeartbeat(now: now)
        #expect(machine.health(for: other) == .off)

        try machine.installEntry(program: folder.appending(path: "bin/missing").path, for: other)
        try other.writeHeartbeat(now: now)
        #expect(machine.health(for: other) == .broken([.programMissing(path: folder.appending(path: "bin/missing").path)]))
        #expect(machine.health() == .ok)
    }
}

@Test func theHeartbeatHoldsTheTickTimeAndTheEntryIdOnTwoLinesAndReadsBack() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        #expect(store.heartbeat() == nil)
        try store.writeHeartbeat(now: now, entry: "0F3C2A51-6E0B-4C4E-9F2D-7A1B3C5D9E80")
        let file = store.home.appending(path: "scheduler/heartbeat")
        #expect(try String(contentsOf: file, encoding: .utf8) == "2026-12-08T10:00:00Z\n0F3C2A51-6E0B-4C4E-9F2D-7A1B3C5D9E80\n")
        #expect(store.heartbeat() == now)
        try store.writeHeartbeat(now: now.addingTimeInterval(60))
        #expect(try String(contentsOf: file, encoding: .utf8) == "2026-12-08T10:01:00Z\n", "a tick without an entry id writes one line")
        #expect(store.heartbeat() == now.addingTimeInterval(60))
        func mode(_ url: URL) throws -> Int { try (FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue }
        #expect(try mode(file) == 0o600)
        #expect(try mode(file.deletingLastPathComponent()) == 0o700)
    }
}

@Test func faultsMakeABrokenSchedulerAndNoFaultsAnOKOne() {
    #expect(SchedulerHealth(faults: []) == .ok)
    #expect(SchedulerHealth(faults: [.notLoaded]) == .broken([.notLoaded]))
}
