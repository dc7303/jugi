import Foundation
import os
@testable import JugiCore
import Testing

private let jobID = try! JobID("weekly-digest")

private func addJob(to store: Store, workingIn folder: URL) throws {
    _ = try store.addJob(
        jobID, settings: JobSettings(name: "Weekly digest", schedule: .hourly, cwd: folder.path), prompt: "Write the digest.",
        now: utc("2026-12-08T09:00:00Z"), calendar: utcCalendar
    )
}

private func exists(_ relativePath: String, in store: Store) -> Bool {
    FileManager.default.fileExists(atPath: store.home.appending(path: relativePath).path)
}

/// The loser of two removals started together says what it says when it comes later.
@Test(arguments: [0, 300])
func ofTwoRemovalsAtOnceOneRemovesTheJobAndTheOtherFindsNoJob(claims: Int) throws {
    try withTemporaryFolder { folder in
        for round in 0..<25 {
            let store = Store(home: folder.appending(component: "home-\(round)", directoryHint: .isDirectory))
            try addJob(to: store, workingIn: folder)
            for index in 0..<claims {
                #expect(try store.claimRun(try #require(RunID("20261101T000000Z-\(index)")), of: jobID) == .claimed)
            }
            let results = OSAllocatedUnfairLock(initialState: [String]())
            DispatchQueue.concurrentPerform(iterations: 2) { _ in
                let result: String
                do {
                    try store.removeJob(jobID)
                    result = "removed"
                } catch JugiError.jobNotFound {
                    result = "no such job"
                } catch {
                    result = "\(error)"
                }
                results.withLock { $0.append(result) }
            }
            #expect(results.withLock { $0.sorted() } == ["no such job", "removed"], "round \(round)")
            #expect(!exists("jobs/weekly-digest", in: store), "round \(round)")
            #expect(!exists("runs/weekly-digest", in: store), "round \(round)")
        }
    }
}

/// A job folder without job.json is not a job to list, show, or edit, so add says what it is and how to remove it.
@Test(arguments: [["prompt.md"], [], ["notes.txt"]])
func addNamesAJobFolderWithoutJobJSONAndRmRemovesIt(files: [String]) throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let leftover = store.home.appending(path: "jobs/weekly-digest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        for file in files { try write("Left behind.", to: leftover.appending(component: file)) }

        #expect(throws: JugiError.fileSystem(
            path: leftover.path,
            problem: "It holds no job.json, so it is what is left of a job named weekly-digest that was not removed completely. Remove it with jugi rm weekly-digest, then add the job again."
        )) { try addJob(to: store, workingIn: folder) }
        #expect(try store.jobIDs() == [])
        #expect(throws: JugiError.jobNotFound(jobID)) { try store.loadJob(jobID) }

        #expect(try store.removeJobOrLeftovers(jobID) == .leftovers)
        #expect(!exists("jobs/weekly-digest", in: store))
        #expect(!exists("runs/weekly-digest", in: store))
        try addJob(to: store, workingIn: folder)
        #expect(try store.jobIDs() == [jobID])
    }
}

/// Another removal, in another process as a second jugi rm is, that takes the same fcntl lock. After the line "go", it
/// deletes in rm's order up to the lock file and prints "deleted the lock file". After the next "go", it deletes the
/// runs folder unless it is gone, lets go of the lock, and prints "done".
private func otherRemoval(of store: Store) throws -> ScriptProcess {
    let removal = try ScriptProcess("""
        import fcntl, os, shutil, sys
        job, runs = sys.argv[1], sys.argv[2]
        lock_path = os.path.join(runs, ".lock")
        print("ready", flush=True)
        sys.stdin.readline()
        os.makedirs(runs, exist_ok=True)
        lock = open(lock_path, "a")
        fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        os.unlink(os.path.join(job, "job.json"))
        shutil.rmtree(job)
        for name in os.listdir(runs):
            if name != ".lock":
                shutil.rmtree(os.path.join(runs, name))
        os.unlink(lock_path)
        print("deleted the lock file", flush=True)
        sys.stdin.readline()
        if os.path.isdir(runs):
            os.rmdir(runs)
        lock.close()
        print("done", flush=True)
        """, store.jobFolder(jobID).path, store.runsFolder(of: jobID).path)
    guard removal.readLine() == "ready" else { throw Failure("the other removal did not start") }
    return removal
}

/// The other removal deleted everything but the empty runs folder, so this one takes the lock on a lock file that it
/// creates again, finds nothing else, and says what a later rm says.
@Test func aRemovalThatFindsNothingLeftOnceItHoldsTheLockSaysThereIsNoSuchJob() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try addJob(to: store, workingIn: folder)
        #expect(try store.claimRun(try #require(RunID("20261208T100000Z-s")), of: jobID) == .claimed)
        let other = try otherRemoval(of: store)
        defer { other.stop() }
        other.send("go")
        #expect(other.readLine() == "deleted the lock file")

        #expect(throws: JugiError.jobNotFound(jobID)) { try store.removeJobOrLeftovers(jobID) }
        #expect(!exists("jobs/weekly-digest", in: store))
        #expect(!exists("runs/weekly-digest", in: store))
        other.send("go")
        #expect(other.readLine() == "done")
    }
}

/// The other removal deletes the runs folder between the moment this one opens the lock file and the moment it locks
/// it, so taking the lock again fails because the folder is gone. This removal looks again and finds no job.
@Test func aRemovalWhoseRunsFolderAnotherRemovalDeletedLooksAgainAndFindsNoJob() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try addJob(to: store, workingIn: folder)
        nonisolated(unsafe) let other = try otherRemoval(of: store)
        defer { other.stop() }
        let opened = OSAllocatedUnfairLock(initialState: false)

        #expect(throws: JugiError.jobNotFound(jobID)) {
            try store.removeJob(jobID, patience: .seconds(2), afterOpeningLockFile: {
                guard !opened.withLock({ $0 }) else { return }
                opened.withLock { $0 = true }
                other.send("go")
                #expect(other.readLine() == "deleted the lock file")
                other.send("go")
                #expect(other.readLine() == "done")
            })
        }
        #expect(opened.withLock { $0 })
        #expect(!exists("jobs/weekly-digest", in: store))
        #expect(!exists("runs/weekly-digest", in: store))
    }
}

/// A person who deletes job.json by hand while a run holds the job lock leaves a job that is still running, so rm and
/// add both say so, and once the run ends, rm removes what is left.
@Test func rmAndAddSayAJobIsRunningWhenItsJobJSONIsDeletedWhileARunHoldsTheLock() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try addJob(to: store, workingIn: folder)
        try FileManager.default.createDirectory(at: store.runsFolder(of: jobID), withIntermediateDirectories: true)
        let run = try OtherProcess.holdingLock(on: store.lock(of: jobID).url)
        defer { run.kill() }
        try FileManager.default.removeItem(at: store.jobFile(jobID))

        #expect(throws: JugiError.jobRunning(jobID)) { try store.removeJobOrLeftovers(jobID) }
        #expect(throws: JugiError.jobRunning(jobID)) { try addJob(to: store, workingIn: folder) }
        #expect(exists("jobs/weekly-digest/prompt.md", in: store))

        run.kill()
        #expect(try store.removeJobOrLeftovers(jobID) == .leftovers)
        #expect(!exists("jobs/weekly-digest", in: store))
        #expect(!exists("runs/weekly-digest", in: store))
    }
}

/// A run that claims a folder and takes the lock just after rm deleted the lock file. It holds the lock for `hold`
/// seconds and then deletes what it created, as a run whose job is gone does, or with `hold` "until-told" it holds the
/// lock until it reads a line. Before it lets go, it prints whether its claim was still there.
private func startingRun(in store: Store, hold: String) throws -> ScriptProcess {
    let run = try ScriptProcess("""
        import fcntl, os, sys, time
        runs, lock_path, hold = sys.argv[1], sys.argv[2], sys.argv[3]
        claim = os.path.join(runs, "20261208T100000Z-s")
        print("ready", flush=True)
        sys.stdin.readline()
        os.mkdir(claim, 0o700)
        lock = open(lock_path, "a")
        fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        print("locked", flush=True)
        if hold == "until-told":
            sys.stdin.readline()
        else:
            time.sleep(float(hold))
        kept = os.path.isdir(claim)
        print("kept" if kept else "deleted", flush=True)
        if kept and hold != "until-told":
            os.rmdir(claim)
            os.unlink(lock_path)
            os.rmdir(runs)
        """, store.runsFolder(of: jobID).path, store.lock(of: jobID).url.path, hold)
    guard run.readLine() == "ready" else { throw Failure("the run did not start") }
    return run
}

@Test func removeWaitsForARunThatHoldsTheLockToDeleteWhatItCreated() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try addJob(to: store, workingIn: folder)
        let run = try startingRun(in: store, hold: "0.3")
        defer { run.stop() }

        let removal = try store.removeJob(jobID, patience: .seconds(20)) {
            run.send("go")
            #expect(run.readLine() == "locked")
        }
        #expect(removal == .job)
        #expect(run.readLine() == "kept")
        #expect(!exists("runs/weekly-digest", in: store))
        #expect(try store.jobIDs() == [])
    }
}

@Test func removeNeverDeletesWhatARunThatHoldsTheLockCreatedAndStopsAfterItsPatience() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try addJob(to: store, workingIn: folder)
        let run = try startingRun(in: store, hold: "until-told")
        defer { run.stop() }

        #expect(throws: JugiError.changedWhileRemoving(jobID)) {
            try store.removeJob(jobID, patience: .milliseconds(300)) {
                run.send("go")
                #expect(run.readLine() == "locked")
            }
        }
        run.send("release")
        #expect(run.readLine() == "kept")
        run.stop()

        #expect(try store.removeJobOrLeftovers(jobID) == .leftovers)
        #expect(!exists("runs/weekly-digest", in: store))
    }
}

/// Every entry below `folder` by its path, with a file's contents and a link's target, so that a change shows.
private func snapshot(of folder: URL) throws -> [String: String] {
    var found: [String: String] = [:]
    let files = FileManager.default
    for path in try files.subpathsOfDirectory(atPath: folder.path) {
        let url = folder.appending(path: path)
        if let target = try? files.destinationOfSymbolicLink(atPath: url.path) {
            found[path] = "link to \(target)"
        } else if let data = files.contents(atPath: url.path) {
            found[path] = "file \(data.base64EncodedString())"
        } else {
            found[path] = "folder"
        }
    }
    return found
}

/// Moves the folder at `linked` below the home out to `outside`, puts files beside what it held, and leaves a symbolic
/// link to it in its place.
private func link(_ linked: String, of store: Store, to outside: URL) throws -> URL {
    let link = store.home.appending(path: linked)
    let target = outside.appending(path: linked)
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: link, to: target)
    try write("Kept.", to: target.appending(path: "precious.txt"))
    try write("Kept too.", to: target.appending(path: "photos/a.jpg"))
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    return link
}

/// rm deletes nothing behind a symbolic link, and taking the job lock through a link at runs/<id> would create the
/// lock file behind it. So rm leaves a job with a link on the way to its folders as it is, and says which link it left
/// and how to remove the job. Removing the job by hand waits until no run of it is going, whose folder it would delete.
/// Deleting a link at runs/<id> waits until the job is paused, because the claims of its fire times lie behind it.
@Test(arguments: ["jobs/weekly-digest", "runs/weekly-digest", "jobs", "runs"])
func rmLeavesAJobWithALinkOnTheWayToItsFoldersAndEverythingBehindTheLink(linked: String) throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try addJob(to: store, workingIn: folder)
        #expect(try store.claimRun(try #require(RunID("20261208T100000Z-s")), of: jobID) == .claimed)
        let link = try link(linked, of: store, to: folder.appending(component: "outside"))
        let before = try snapshot(of: folder)

        let home = store.home.path
        let fix = switch linked {
        case "jobs/weekly-digest": "Delete the link with rm \(link.path), then run jugi rm weekly-digest again."
        case "runs/weekly-digest": "Run jugi pause weekly-digest first, then delete the link with rm \(link.path). Then run jugi rm weekly-digest again."
        default: "jugi show weekly-digest says whether a run of it is going. When none is, remove the job by hand, such as with rm -r \(home)/jobs/weekly-digest \(home)/runs/weekly-digest."
        }
        #expect(throws: JugiError.fileSystem(
            path: link.path, problem: "It is a symbolic link, and jugi rm deletes nothing behind one, so it left weekly-digest as it was. \(fix)"
        )) { try store.removeJobOrLeftovers(jobID) }
        #expect(try snapshot(of: folder) == before)
    }
}

/// A job that does not exist has no folder to delete by hand, so rm says that there is no such job whatever link lies
/// on the way, changes nothing, and gives no `rm -r` that a person could paste with no folder or the wrong one.
@Test(arguments: ["jobs", "runs"])
func rmOfAJobThatDoesNotExistSaysSoWhenJobsOrRunsIsALink(linked: String) throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try addJob(to: store, workingIn: folder)
        #expect(try store.claimRun(try #require(RunID("20261208T100000Z-s")), of: jobID) == .claimed)
        _ = try link(linked, of: store, to: folder.appending(component: "outside"))
        let before = try snapshot(of: folder)
        let missing = try JobID("no-such-job")

        #expect(throws: JugiError.jobNotFound(missing)) { try store.removeJobOrLeftovers(missing) }
        #expect(try snapshot(of: folder) == before)
    }
}

/// A link that takes the place of a job's folder after rm looked for links still loses nothing behind it, because rm
/// deletes each entry by name in a folder that it opened without following a link. rm stops, names the link, and says
/// how to go on.
@Test(arguments: ["jobs/weekly-digest", "runs/weekly-digest"])
func aLinkThatAppearsWhileRmRemovesTheJobLosesNothingBehindIt(linked: String) throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try addJob(to: store, workingIn: folder)
        #expect(try store.claimRun(try #require(RunID("20261208T100000Z-s")), of: jobID) == .claimed)
        let outside = folder.appending(component: "outside")
        let linkedBefore = OSAllocatedUnfairLock<[String: String]?>(initialState: nil)

        let linkPath = store.home.appending(path: linked).path
        #expect(throws: JugiError.fileSystem(
            path: linkPath,
            problem: "It is a symbolic link, and jugi rm deletes nothing behind one, so it stopped. Delete the link with rm \(linkPath), then run jugi rm weekly-digest again."
        )) {
            try store.removeJob(jobID, patience: .seconds(2), afterOpeningLockFile: {
                linkedBefore.withLock { taken in
                    guard taken == nil else { return }
                    do {
                        _ = try link(linked, of: store, to: outside)
                        taken = try snapshot(of: outside)
                    } catch {
                        Issue.record(error)
                    }
                }
            })
        }
        #expect(try linkedBefore.withLock { $0 } == snapshot(of: outside))
    }
}

/// A job added again under the same id owns the runs folder from then on, so rm leaves what its runs write.
@Test func aJobAddedAgainWhileRemoveFinishesKeepsWhatItsRunsWrite() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try addJob(to: store, workingIn: folder)
        let started = utc("2026-12-08T10:00:00Z")
        let run = Run(
            id: .manual(startedAt: started), jobID: jobID, trigger: .manual, startedAt: started,
            ending: .init(at: started.addingTimeInterval(60), outcome: .succeeded(summary: "Wrote the digest.")), agent: .claude
        )

        let removal = try store.removeJob(jobID, patience: .seconds(20)) {
            do {
                try addJob(to: store, workingIn: folder)
                #expect(try store.claimRun(run.id, of: jobID) == .claimed)
                try store.saveRun(run)
            } catch {
                Issue.record(error)
            }
        }
        #expect(removal == .job)
        #expect(try store.jobIDs() == [jobID])
        #expect(try store.loadRun(run.id, of: jobID) == run)
    }
}
