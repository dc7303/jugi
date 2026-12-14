import Foundation
@testable import JugiCore
import Testing

private let jobID = try! JobID("daily-report")
private let addedAt = utc("2026-12-01T00:00:00Z")
private let now = utc("2026-12-09T12:00:00Z")
private let nextFire = utc("2026-12-10T10:00:00Z")
private let gitHubLogin = Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login")

/// Longer than a runs folder's last change must be old before the listing rule keeps what it read.
private let settleWait = TimeInterval(RunListing.settleNanoseconds) / 1e9 + 0.1

private func hourAgo() -> Date {
    Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 3600).rounded(.down))
}

private func lastChange(of folder: URL) throws -> Date {
    var info = stat()
    guard stat(folder.path, &info) == 0 else { throw Failure("stat \(folder.path) failed") }
    let times = [info.st_mtimespec, info.st_ctimespec].map { Int64($0.tv_sec) * 1_000_000_000 + Int64($0.tv_nsec) }
    return Date(timeIntervalSince1970: Double(times.max()!) / 1e9)
}

private func plainSort(of runs: URL) throws -> [RunID] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []
    return names.compactMap(RunID.init(_:)).sorted()
}

private func withDiskImage(_ type: String, in folder: URL, _ body: (URL) throws -> Void) throws {
    let image = folder.appending(component: "volume.dmg")
    let mountPoint = folder.appending(component: "volume", directoryHint: .isDirectory)
    try hdiutil("create", "-size", "40m", "-fs", type, "-volname", "JUGITEST", image.path)
    try hdiutil("attach", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint.path, image.path)
    defer { try? hdiutil("detach", "-force", mountPoint.path) }
    try body(mountPoint)
}

private func hdiutil(_ verb: String, _ arguments: String...) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/hdiutil")
    process.arguments = [verb, "-quiet"] + arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Failure("hdiutil \(verb) \(arguments.joined(separator: " ")) ended with \(process.terminationStatus)")
    }
}

private struct Home {
    let folder: URL
    var store: Store { Store(home: folder.appending(component: "home", directoryHint: .isDirectory)) }
    var runs: URL { store.home.appending(path: "runs/\(jobID)", directoryHint: .isDirectory) }

    init(_ folder: URL) throws {
        self.folder = folder
        try add()
    }

    func add() throws {
        var settings = JobSettings(name: "Daily report", schedule: try CronSchedule("0 10 * * *"), cwd: folder.path)
        settings.historyDays = 3
        _ = try store.addJob(jobID, settings: settings, prompt: "Summarize yesterday.", now: addedAt, calendar: utcCalendar)
    }

    @discardableResult
    func run(_ start: String, _ outcome: Outcome? = .succeeded(summary: "Posted the report."), manual suffix: String? = nil) throws -> Run {
        let started = utc(start)
        let id = suffix.map { RunID(String(RunID.scheduled(for: started).rawValue.dropLast()) + $0)! } ?? .scheduled(for: started)
        let run = Run(
            id: id, jobID: jobID, trigger: suffix == nil ? .scheduled(for: started) : .manual, startedAt: started,
            ending: outcome.map { Run.Ending(at: started.addingTimeInterval(60), outcome: $0) }, agent: .claude
        )
        #expect(try store.claimRun(run.id, of: jobID) == .claimed)
        try store.saveRun(run)
        return run
    }

    func status() throws -> JobStatus {
        try store.status(of: store.loadJob(jobID), now: now, calendar: utcCalendar)
    }

    func plainRunIDs() throws -> [RunID] {
        try plainSort(of: runs)
    }

    func plainStatus() throws -> JobStatus {
        let runs = try plainRunIDs().reversed().compactMap { try store.loadRun($0, of: jobID) }
        return JobStatus(job: try store.loadJob(jobID), runs: runs, lockHeld: try store.lock(of: jobID).isHeld(), now: now, calendar: utcCalendar)
    }

    /// Writing the modification time sets the change time to now.
    func settle(at time: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: runs.path)
        Thread.sleep(forTimeInterval: settleWait)
    }

    func expectFresh(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try store.runIDs(of: jobID) == plainRunIDs(), comment, sourceLocation: sourceLocation)
        #expect(try status() == plainStatus(), comment, sourceLocation: sourceLocation)
    }
}

@Test func theListingIsThePlainSortOfTheRunIDsInTheFolder() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder)
        try home.run("2026-12-08T10:00:00Z")
        try home.run("2026-12-08T10:00:00Z", .blocked(gitHubLogin), manual: "ab12")
        try home.run("2026-12-08T10:00:00Z", .failed(exitCode: 1, message: "crashed"), manual: "zz99")
        try home.run("2026-12-08T10:00:00Z", .skipped(.overlap), manual: "a")
        #expect(try home.store.claimRun(.scheduled(for: utc("2026-12-08T11:00:00Z")), of: jobID) == .claimed)
        try home.store.lock(of: jobID).tryAcquire()?.release()
        for name in ["notes.txt", "20261208T100000Z", "20261208T100000Z-AB", "20261208T100000Z-ä", "2026128T100000Z-s"] {
            try write("not a run", to: home.runs.appending(component: name))
        }
        for name in [".20261208T110000Z-s.6F1C.tmp", "20261208T1000000Z-s", "archive"] {
            try FileManager.default.createDirectory(at: home.runs.appending(component: name), withIntermediateDirectories: true)
        }

        let expected = ["20261208T100000Z-a", "20261208T100000Z-ab12", "20261208T100000Z-s", "20261208T100000Z-zz99", "20261208T110000Z-s"]
        #expect(try home.store.runIDs(of: jobID).map(\.rawValue) == expected)
        #expect(try home.store.runIDs(of: jobID) == home.plainRunIDs())
        #expect(try home.status() == home.plainStatus())
        #expect(try home.status() == .idle(
            last: LastRun(runID: RunID("20261208T100000Z-zz99")!, outcome: .failed(exitCode: 1, message: "crashed"), endedAt: utc("2026-12-08T10:01:00Z")),
            nextFire: nextFire
        ))

        try home.settle(at: hourAgo())
        for _ in 0..<2 { try home.expectFresh("a listing that may be kept") }
        #expect(try home.store.runIDs(of: jobID).map(\.rawValue) == expected)
    }
}

@Test func runIDsAreInTheOrderOfTheirNamesWhateverTheirSuffixes() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder)
        let times = ["20261208T095959Z", "20261208T100000Z", "20261208T100001Z", "20261209T000000Z", "20270101T000000Z"]
        let suffixes = ["s", "a", "a0", "ab12", "abcdefgh1", "abcdefgh10", "abcdefgh2", "z", "zzzzzzzzzzzzzzzz", "0", "9"]
        let names = times.flatMap { time in suffixes.map { "\(time)-\($0)" } }
        for name in names.shuffled() {
            try FileManager.default.createDirectory(at: home.runs.appending(component: name), withIntermediateDirectories: true)
        }

        #expect(try home.store.runIDs(of: jobID).map(\.rawValue) == names.sorted())
        try home.settle(at: hourAgo())
        for _ in 0..<2 { #expect(try home.store.runIDs(of: jobID).map(\.rawValue) == names.sorted(), "a listing that may be kept") }
    }
}

@Test func aJobWithoutARunsFolderHasNoRuns() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder)
        #expect(try home.store.runIDs(of: jobID) == [])
        #expect(try home.status() == .idle(last: nil, nextFire: nextFire))
    }
}

@Test func aRunThatEndsWithoutANewFolderIsRead() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder)
        try home.run("2026-12-08T10:00:00Z")
        let going = try home.run("2026-12-09T10:00:00Z", nil)
        try home.settle(at: hourAgo())
        try home.expectFresh("before the run ended")
        #expect(try home.status() == .idle(last: LastRun(runID: going.id, outcome: .interrupted, endedAt: going.startedAt), nextFire: nextFire))

        var ended = going
        ended.ending = .init(at: utc("2026-12-09T10:05:00Z"), outcome: .blocked(gitHubLogin))
        try home.store.saveRun(ended)
        try home.expectFresh("after the run ended")
        #expect(try home.status() == .needsAttention(runID: going.id, block: gitHubLogin, endedAt: utc("2026-12-09T10:05:00Z")))
    }
}

@Test func aRecordReplacedInPlaceIsRead() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder)
        let run = try home.run("2026-12-09T10:00:00Z", .blocked(gitHubLogin))
        try home.settle(at: hourAgo())
        try home.expectFresh("before the record changed")

        var fixed = run
        fixed.ending = .init(at: run.endedAt!, outcome: .succeeded(summary: "Fixed by hand."))
        let file = home.store.runFolder(run.id, of: jobID).appending(component: "run.json")
        let handle = try FileHandle(forUpdating: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(fixed.json.serialized(expandedLevels: 1).utf8))
        try handle.close()
        try home.expectFresh("after the record was replaced in place")
        #expect(try home.status() == .idle(last: LastRun(runID: run.id, outcome: .succeeded(summary: "Fixed by hand."), endedAt: run.endedAt!), nextFire: nextFire))
    }
}

@Test func foldersThatRetentionDeletedAreNoLongerListed() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder)
        let runs = try (3...8).map { try home.run(String(format: "2026-12-%02dT10:00:00Z", $0)) }
        try home.settle(at: hourAgo())
        try home.expectFresh("before retention")

        let expired = try home.store.expiredRuns(of: home.store.loadJob(jobID), now: now, calendar: utcCalendar)
        #expect(expired == runs[0..<4].map(\.id))
        for id in expired.dropLast() { try FileManager.default.removeItem(at: home.store.runFolder(id, of: jobID)) }
        try home.expectFresh("after retention deleted three folders")

        // The last expired folder goes while a new run comes, and the folder gets back the modification time it had, so
        // only its change time says that its entries changed.
        let settled = hourAgo()
        try home.settle(at: settled)
        try home.expectFresh("before a folder went and another came")
        try FileManager.default.removeItem(at: home.store.runFolder(expired.last!, of: jobID))
        let newest = try home.run("2026-12-09T10:00:00Z", .blocked(gitHubLogin))
        try home.settle(at: settled)
        try home.expectFresh("after a folder went and another came")
        #expect(try home.store.runIDs(of: jobID) == runs[4...].map(\.id) + [newest.id])
        #expect(try home.status() == .needsAttention(runID: newest.id, block: gitHubLogin, endedAt: newest.endedAt!))
    }
}

@Test func aJobRemovedAndAddedAgainUnderTheSameIDHasOnlyItsNewRuns() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder)
        try home.run("2026-12-08T10:00:00Z", .blocked(gitHubLogin))
        let settled = hourAgo()
        try home.settle(at: settled)
        try home.expectFresh("before the job was removed")

        // The new runs folder has as many entries as the old one had, and gets the old one's modification time.
        try home.store.removeJob(jobID)
        try home.add()
        let fresh = try home.run("2026-12-08T11:00:00Z")
        try home.settle(at: settled)
        try home.expectFresh("after the job was added again and ran")
        #expect(try home.store.runIDs(of: jobID) == [fresh.id])
        #expect(try home.status() == .idle(last: LastRun(runID: fresh.id, outcome: fresh.outcome!, endedAt: fresh.endedAt!), nextFire: nextFire))

        try home.store.removeJob(jobID)
        try home.add()
        try home.expectFresh("after the job was added again without runs")
        #expect(try home.status() == .idle(last: nil, nextFire: nextFire))
    }
}

@Test func aRunsFolderSettlesWhenItsLastChangeIsOldEnoughForAListingToBeKept() throws {
    try withTemporaryFolder { folder in
        let home = try Home(folder)
        try home.run("2026-12-08T10:00:00Z")
        let changed = try lastChange(of: home.runs)
        func settles(after seconds: TimeInterval) -> TimeInterval? {
            home.store.runsFolderSettles(of: jobID, now: changed.addingTimeInterval(seconds))?.timeIntervalSince(changed)
        }

        #expect(abs(try #require(settles(after: 0.1)) - 0.2) < 1e-6)
        #expect(settles(after: 0.3) == nil)
        #expect(settles(after: -1) == nil, "a last change after now")
        #expect(home.store.runsFolderSettles(of: try JobID("no-runs"), now: changed) == nil)
        try withDiskImage("HFS+", in: folder) { volume in
            let store = Store(home: volume.appending(component: "home", directoryHint: .isDirectory))
            let runs = store.home.appending(path: "runs/\(jobID)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
            #expect(store.runsFolderSettles(of: jobID, now: try lastChange(of: runs)) == nil, "no listing is kept on HFS+")
        }
    }
}

@Test(arguments: ["APFS", "HFS+", "MS-DOS FAT32", "ExFAT"])
func aListingIsThePlainSortWhenAFolderGetsItsOldTimesBack(on fileSystem: String) throws {
    try withTemporaryFolder { folder in
        try withDiskImage(fileSystem, in: folder) { volume in
            let store = Store(home: volume.appending(component: "home", directoryHint: .isDirectory))
            let runs = store.home.appending(path: "runs/\(jobID)", directoryHint: .isDirectory)
            var made = 0
            func makeRun() throws {
                let id = RunID.scheduled(for: addedAt.addingTimeInterval(Double(made) * 60))
                try FileManager.default.createDirectory(at: runs.appending(component: id.rawValue), withIntermediateDirectories: true)
                made += 1
            }
            for _ in 0..<5 { try makeRun() }
            let old = hourAgo()
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: runs.path)
            Thread.sleep(forTimeInterval: settleWait)

            for round in 1...20 {
                #expect(try store.runIDs(of: jobID) == plainSort(of: runs), "\(fileSystem), round \(round), before the change")
                try FileManager.default.removeItem(at: runs.appending(component: try plainSort(of: runs)[0].rawValue))
                try makeRun()
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: runs.path)
                #expect(try store.runIDs(of: jobID) == plainSort(of: runs), "\(fileSystem), round \(round), after the change")
            }
        }
    }
}
