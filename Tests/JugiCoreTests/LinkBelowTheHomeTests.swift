import Foundation
@testable import JugiCore
import Testing

// A run and jugi rm create the job's runs folder, its run folders, and its lock file from the home down, through folders
// opened without following a symbolic link, so neither creates anything behind a link below the home.

/// Every path below `folder`, with what a link leads to and what a file holds, so that a change shows.
private func contents(of folder: URL) throws -> [String: String] {
    var found: [String: String] = [:]
    let files = FileManager.default
    guard files.fileExists(atPath: folder.path) else { return [:] }
    for path in try files.subpathsOfDirectory(atPath: folder.path) {
        let url = folder.appending(path: path)
        if let target = try? files.destinationOfSymbolicLink(atPath: url.path) {
            found[path] = "-> " + target
        } else if let data = files.contents(atPath: url.path) {
            found[path] = String(decoding: data, as: UTF8.self)
        } else {
            found[path] = "folder"
        }
    }
    return found
}

/// Moves the folder at `relativePath` below the home to `target` and leaves a symbolic link to it in its place.
private func replaceWithLink(_ relativePath: String, of store: Store, to target: URL) throws -> URL {
    let link = store.home.appending(path: relativePath)
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: link, to: target)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    return link
}

/// A link at the lock file that leads nowhere: a run and rm each stop with an error that names it and says how to
/// delete it, and neither creates the file that it leads to.
@Test(arguments: ["run", "rm"])
func aLinkAtTheLockFileIsAnErrorThatNamesItAndCreatesNothingBehindIt(command: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let store = fixture.store
        let lock = store.lock(of: fixture.id).url
        let target = folder.appending(path: "outside/created-by-jugi")
        try FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: lock.path, withDestinationPath: target.path)

        if command == "run" {
            #expect(throws: JugiError.fileSystem(
                path: lock.path,
                problem: "It is a symbolic link, and jugi run creates nothing behind one, so the run did not start. Delete the link with rm \(lock.path), then run jugi run daily-report again."
            )) { try fixture.runner().run(fixture.id, trigger: .manual) }
            #expect(!fixture.agentStarted)
            #expect(try store.runIDs(of: fixture.id) == [])
        } else {
            #expect(throws: JugiError.fileSystem(
                path: lock.path,
                problem: "It is a symbolic link, and jugi rm deletes nothing behind one, so it left daily-report as it was. Delete the link with rm \(lock.path), then run jugi rm daily-report again."
            )) { try store.removeJob(fixture.id) }
            #expect(try store.loadJob(fixture.id).id == fixture.id)
        }
        #expect(!FileManager.default.fileExists(atPath: target.path), "nothing was created behind the link")
    }
}

/// The lock itself never creates the file that a link at its name leads to, also when the link appears after the
/// first try to lock, and it names the link, whether the link leads nowhere or to itself.
@Test(arguments: [false, true])
func takingALockWhoseFileIsALinkCreatesNothingBehindIt(loop: Bool) throws {
    try withTemporaryFolder { folder in
        let home = folder.appending(component: "home", directoryHint: .isDirectory)
        let runs = home.appending(path: "runs/daily-report", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        let lock = JobLock(url: runs.appending(component: ".lock"), home: home)
        let target = loop ? lock.url.path : folder.appending(component: "created-by-jugi").path
        try FileManager.default.createSymbolicLink(atPath: lock.url.path, withDestinationPath: target)
        #expect(throws: LinkInTheWay(path: lock.url.path)) { try lock.tryAcquire() }

        try FileManager.default.removeItem(atPath: lock.url.path)
        #expect(throws: LinkInTheWay(path: lock.url.path)) {
            try lock.tryAcquire(afterOpening: {
                // The file that was opened goes, and a link takes its name before the lock looks at it again.
                unlink(lock.url.path)
                symlink(target, lock.url.path)
            })
        }
        #expect(loop || !FileManager.default.fileExists(atPath: target))
    }
}

/// A run whose runs folder, or whose job's runs folder, is a link starts nothing and creates nothing behind it, and
/// says how to put the folder that the link leads to in its place while the job is paused. The folder behind the link
/// is empty, so a run that followed the link would create its folders there.
@Test(arguments: ["runs", "runs/daily-report"])
func aRunWithALinkAtItsRunsFolderCreatesNothingBehindIt(linked: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: physical(folder))
        let store = fixture.store
        try FileManager.default.createDirectory(at: store.home.appending(path: linked), withIntermediateDirectories: true)
        let outside = fixture.folder.appending(component: "outside")
        let moved = outside.appending(component: "moved")
        let link = try replaceWithLink(linked, of: store, to: moved)
        let before = try contents(of: outside)

        #expect(throws: JugiError.fileSystem(
            path: link.path,
            problem: "It is a symbolic link, and jugi run creates nothing behind one, so the run did not start. Run jugi pause daily-report first, then delete the link with rm \(link.path). To keep the runs that it leads to, put their folder in its place with mv \(moved.path) \(link.path). Then run jugi resume daily-report, and run jugi run daily-report again. To keep the runs on another disk, link the whole jugi home instead."
        )) { try fixture.runner().run(fixture.id, trigger: .manual) }
        #expect(try contents(of: outside) == before)
        #expect(!fixture.agentStarted)
    }
}

/// jugi run, jugi rm, and retention each replace this error with what fits what they were doing, so by itself it says
/// only what happened.
@Test func aLinkInTheWayByItselfGivesNoFix() {
    #expect(LinkInTheWay(path: "/Users/someone/.jugi/runs").description == "/Users/someone/.jugi/runs is a symbolic link where jugi expected one of its folders or its lock file, so jugi created and deleted nothing behind it.")
}

/// A run that finds its job gone deletes what it created by name in folders that it opens without following a link,
/// so a link that took the place of the runs folder or of the job's runs folder loses nothing behind it.
@Test(arguments: ["runs", "runs/daily-report"])
func discardingAClaimDeletesNothingBehindALinkOnTheWay(linked: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let store = fixture.store
        let run = RunID.manual(startedAt: RunFixture.clock)
        #expect(try store.claimRun(run, of: fixture.id) == .claimed)
        let outside = folder.appending(component: "outside")
        let link = try replaceWithLink(linked, of: store, to: outside.appending(component: "moved"))
        let before = try contents(of: outside)

        #expect(throws: LinkInTheWay(path: link.path)) { try store.discardClaim(run, of: fixture.id, holding: nil) }
        #expect(try contents(of: outside) == before)
    }
}

/// A link that takes the place of the runs folder or of the job's runs folder while runs claim and lock, swapped in
/// and out by another thread, never gets a run folder or a lock file created behind it.
@Test(arguments: ["runs", "runs/daily-report"])
func aLinkSwappedInWhileRunsClaimAndLockGetsNothingCreatedBehindIt(linked: String) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let store = fixture.store
        let place = store.home.appending(path: linked)
        try FileManager.default.createDirectory(at: store.runsFolder(of: fixture.id), withIntermediateDirectories: true)
        let outside = folder.appending(component: "outside", directoryHint: .isDirectory)
        try write("Kept.", to: outside.appending(path: "target/precious.txt"))
        let swapped = place.deletingLastPathComponent().appending(component: place.lastPathComponent + ".swapped")
        try FileManager.default.createSymbolicLink(at: swapped, withDestinationURL: outside.appending(component: "target"))
        let before = try contents(of: outside)

        let stop = Atomic(false)
        let swapper = Thread {
            while !stop.value { renamex_np(place.path, swapped.path, UInt32(RENAME_SWAP)) }
        }
        swapper.start()
        for round in 0..<400 {
            let run = RunID.manual(startedAt: RunFixture.clock.addingTimeInterval(Double(round)))
            guard (try? store.claimRun(run, of: fixture.id)) == .claimed else { continue }
            if let held = try? store.lock(of: fixture.id).tryAcquire() { held.release() }
        }
        stop.value = true
        while !swapper.isFinished { Thread.sleep(forTimeInterval: 0.001) }

        #expect(try contents(of: outside) == before, "nothing was created behind the link")
    }
}

/// A link that takes the place of the runs folder while jugi rm creates the job's runs folder to lock it, as for a
/// job that never ran, gets nothing created behind it.
@Test func aLinkSwappedInWhileRmCreatesTheRunsFolderGetsNothingCreatedBehindIt() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let id = try JobID("daily-report")
        let place = store.home.appending(component: "runs")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let outside = folder.appending(component: "outside", directoryHint: .isDirectory)
        try write("Kept.", to: outside.appending(path: "target/precious.txt"))
        let swapped = store.home.appending(component: "runs.swapped")
        try FileManager.default.createSymbolicLink(at: swapped, withDestinationURL: outside.appending(component: "target"))
        let before = try contents(of: outside)

        let stop = Atomic(false)
        let swapper = Thread {
            while !stop.value { renamex_np(place.path, swapped.path, UInt32(RENAME_SWAP)) }
        }
        swapper.start()
        for _ in 0..<150 {
            _ = try? store.addJob(
                id, settings: JobSettings(schedule: .hourly, cwd: folder.path), prompt: "Report.",
                now: utc("2026-12-08T09:00:00Z"), calendar: utcCalendar
            )
            _ = try? store.removeJob(id)
        }
        stop.value = true
        while !swapper.isFinished { Thread.sleep(forTimeInterval: 0.001) }

        #expect(try contents(of: outside) == before, "nothing was created or deleted behind the link")
    }
}

/// A flag that two threads share.
private final class Atomic: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) { stored = value }

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
