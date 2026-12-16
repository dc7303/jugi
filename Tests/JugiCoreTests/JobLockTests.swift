import Foundation
import os
@testable import JugiCore
import Testing

private func withLock(_ body: (JobLock) throws -> Void) throws {
    try withTemporaryFolder { folder in try body(JobLock(url: folder.appending(component: ".lock"), home: folder)) }
}

@Test func aLockTakenHereIsSeenFromAnotherProcess() throws {
    try withLock { lock in
        #expect(try !OtherProcess.seesLockHeld(on: lock.url))
        let held = try #require(try lock.tryAcquire())
        #expect(try OtherProcess.seesLockHeld(on: lock.url))
        // Asking in the process that holds the lock must not drop it.
        #expect(try lock.isHeld())
        #expect(try OtherProcess.seesLockHeld(on: lock.url))
        held.release()
        #expect(try !OtherProcess.seesLockHeld(on: lock.url))
        #expect(try !lock.isHeld())
    }
}

@Test func aLockHeldByAnotherProcessIsSeenHereAndFreedWhenThatProcessDies() throws {
    try withLock { lock in
        let other = try OtherProcess.holdingLock(on: lock.url)
        #expect(try lock.isHeld())
        #expect(try lock.tryAcquire() == nil)
        other.kill()
        #expect(try !lock.isHeld())
        let held = try #require(try lock.tryAcquire())
        held.release()
    }
}

@Test func theHolderOfTheLockIsTheProcessThatHoldsIt() throws {
    try withLock { lock in
        #expect(try lock.holder() == nil)
        let other = try OtherProcess.holdingLock(on: lock.url)
        #expect(try lock.holder() == other.pid)
        other.kill()
        #expect(try lock.holder() == nil)
        let held = try #require(try lock.tryAcquire())
        #expect(try lock.holder() == getpid())
        held.release()
    }
}

@Test func oneProcessCannotTakeTheLockTwice() throws {
    try withLock { lock in
        let first = try #require(try lock.tryAcquire())
        #expect(try lock.tryAcquire() == nil)
        first.release()
        first.release()
        let second = try #require(try lock.tryAcquire())
        #expect(try OtherProcess.seesLockHeld(on: lock.url))
        second.release()
    }
}

/// A home may be a link, so a lock reached through a link at the home is the same lock.
@Test func aLockReachedThroughAnotherSpellingOfItsPathIsTheSameLock() throws {
    try withTemporaryFolder { folder in
        let real = folder.appending(component: "real", directoryHint: .isDirectory)
        let alias = folder.appending(component: "alias", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        let lock = JobLock(url: real.appending(component: ".lock"), home: real)
        let sameLock = JobLock(url: alias.appending(component: ".lock"), home: alias)

        let held = try #require(try lock.tryAcquire())
        #expect(try sameLock.isHeld())
        #expect(try sameLock.tryAcquire() == nil)
        #expect(try OtherProcess.seesLockHeld(on: lock.url))
        held.release()
        #expect(try !sameLock.isHeld())
        #expect(try !OtherProcess.seesLockHeld(on: lock.url))
    }
}

@Test func aLockFileThatDoesNotExistIsNotHeld() throws {
    try withLock { lock in
        let held = try lock.isHeld()
        #expect(!held)
        #expect(!FileManager.default.fileExists(atPath: lock.url.path))
    }
}

@Test func theLockFileIsCreatedReadableOnlyByItsOwner() throws {
    try withLock { lock in
        let held = try #require(try lock.tryAcquire())
        defer { held.release() }
        let mode = try FileManager.default.attributesOfItem(atPath: lock.url.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }
}

@Test func aReaderAskingInALoopNeverMakesATakerInAnotherProcessFail() throws {
    try withLock { lock in
        try lock.tryAcquire()?.release()
        let taker = try OtherProcess.takingAndFreeingLock(on: lock.url, for: 0.3)
        var asked = 0
        while taker.isRunning {
            _ = try lock.isHeld()
            asked += 1
        }
        let counts = taker.readLine().split(separator: " ").compactMap { Int($0) }
        try #require(counts.count == 2)
        #expect(counts[0] > 0 && asked > 0)
        #expect(counts[1] == 0, "\(counts[1]) of \(counts[0]) tries found the lock taken while this process only asked")
    }
}

@Test func aLockIsOnTheFileItsPathNamesEvenWhenTheFileIsDeletedWhileTakingIt() throws {
    try withLock { lock in
        let path = lock.url.path
        let openings = OSAllocatedUnfairLock(initialState: 0)
        let held = try #require(try lock.tryAcquire(afterOpening: {
            openings.withLock { count in
                count += 1
                if count == 1 { unlink(path) }
            }
        }))
        #expect(try lock.isHeld())
        #expect(try OtherProcess.seesLockHeld(on: lock.url))
        held.release()
    }
}

@Test func takingTheLockGivesUpWhenItsFileIsDeletedEveryTime() throws {
    try withLock { lock in
        let path = lock.url.path
        #expect(throws: JugiError.self) { try lock.tryAcquire(afterOpening: { unlink(path) }) }
    }
}

@Test func takingTheLockDoesNotRecreateAFolderDeletedWhileTakingIt() throws {
    try withTemporaryFolder { folder in
        let runs = folder.appending(component: "runs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        let lock = JobLock(url: runs.appending(component: ".lock"), home: folder)
        let path = lock.url.path
        #expect(throws: JugiError.fileSystem(path: path, problem: "No such file or directory")) {
            try lock.tryAcquire(afterOpening: { unlink(path); rmdir(runs.path) })
        }
        #expect(!FileManager.default.fileExists(atPath: runs.path))
    }
}

@Test func statusAndRemoveFollowTheLockOfARunInAnotherProcess() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let id = try JobID("daily-report")
        let now = utc("2026-12-08T09:30:00Z")
        var job = try store.addJob(
            id, settings: JobSettings(name: "Daily report", schedule: .hourly, cwd: folder.path), prompt: "Report.",
            now: utc("2026-12-08T09:00:00Z"), calendar: utcCalendar
        )
        let run = Run(id: .manual(startedAt: utc("2026-12-08T09:10:00Z")), jobID: id, trigger: .manual, startedAt: utc("2026-12-08T09:10:00Z"), agent: .claude)
        #expect(try store.claimRun(run.id, of: id) == .claimed)
        try store.saveRun(run)

        let other = try OtherProcess.holdingLock(on: store.lock(of: id).url)
        job = try store.loadJob(id)
        #expect(try store.status(of: job, now: now, calendar: utcCalendar) == .running(run))
        #expect(throws: JugiError.jobRunning(id)) { try store.removeJob(id) }
        #expect(try store.loadJob(id) == job)

        other.kill()
        #expect(try store.status(of: job, now: now, calendar: utcCalendar)
            == .idle(last: LastRun(runID: run.id, outcome: .failed(exitCode: nil, message: "the run stopped without recording an outcome"), endedAt: run.startedAt), nextFire: utc("2026-12-08T10:00:00Z")))
        try store.removeJob(id)
        #expect(try store.jobIDs() == [])
    }
}
