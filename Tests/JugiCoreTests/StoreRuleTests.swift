import Foundation
import JugiCore
import Testing

private let jobID = try! JobID("weekly-digest")
private let addedAt = utc("2026-12-08T09:00:00Z")

private func addJob(to store: Store, workingIn folder: URL) throws -> Job {
    try store.addJob(
        jobID, settings: JobSettings(name: "Weekly digest", schedule: .hourly, cwd: folder.path), prompt: "Write the digest.",
        now: addedAt, calendar: utcCalendar
    )
}

/// A run takes the lock before it writes its record. When it starts while status reads the runs, status sees the record
/// but found the lock free at its first look, so only a second look at the lock tells a run that is going from one that
/// stopped. Each round starts such a run while status is read over and over.
@Test func aRunThatStartsWhileStatusReadsTheRunsIsRunningAndNeverStopped() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        let job = try addJob(to: store, workingIn: folder)
        let started = utc("2026-12-08T10:00:00Z")
        let run = Run(id: .scheduled(for: started), jobID: jobID, trigger: .scheduled(for: started), startedAt: started, agent: .claude)
        #expect(try store.claimRun(run.id, of: jobID) == .claimed)
        try store.saveRun(run)
        let runs = store.home.appending(path: "runs/weekly-digest", directoryHint: .isDirectory)
        let record = runs.appending(path: "\(run.id)/run.json")
        let waiting = runs.appending(path: "\(run.id)/run.json.waiting")
        try FileManager.default.moveItem(at: record, to: waiting)
        // Names that are not runs make each read of the runs folder slow, so most of a status read lies between its
        // first look at the lock and its read of the newest record.
        for index in 0..<5000 {
            FileManager.default.createFile(atPath: runs.appending(component: "padding-\(index)").path, contents: nil)
        }
        let starter = try ScriptProcess("""
            import fcntl, os, random, sys, time
            lock_path, waiting, record = sys.argv[1], sys.argv[2], sys.argv[3]
            print("ready", flush=True)
            for line in sys.stdin:
                if line.strip() == "start":
                    time.sleep(random.uniform(0, 0.01))
                    lock = open(lock_path, "a")
                    fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    os.rename(waiting, record)
                    print("started", flush=True)
                else:
                    os.rename(record, waiting)
                    lock.close()
                    print("stopped", flush=True)
            """, store.lock(of: jobID).url.path, waiting.path, record.path)
        defer { starter.stop() }
        try #require(starter.readLine() == "ready")

        let now = utc("2026-12-08T10:30:00Z")
        for round in 0..<10 {
            starter.send("start")
            var stopped = 0
            var running = false
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while !running, ContinuousClock.now < deadline {
                switch try store.status(of: job, now: now, calendar: utcCalendar) {
                case .running(let current): running = current == run
                case .idle(let last?, _) where last.runID == run.id: stopped += 1
                default: break
                }
            }
            #expect(running, "round \(round)")
            #expect(stopped == 0, "round \(round): status called the run stopped \(stopped) times while it held the lock")
            #expect(starter.readLine() == "started")
            starter.send("stop")
            #expect(starter.readLine() == "stopped")
        }
    }
}

/// Every file goes to a temporary name first and is then renamed into place, so a reader that opened a file before a
/// write still reads the whole file as it was, and never a file that is half written.
@Test func aReaderThatOpenedAFileBeforeAWriteReadsItWholeAsItWas() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        _ = try addJob(to: store, workingIn: folder)
        let started = utc("2026-12-08T10:00:00Z")
        var run = Run(id: .scheduled(for: started), jobID: jobID, trigger: .scheduled(for: started), startedAt: started, agent: .claude)
        #expect(try store.claimRun(run.id, of: jobID) == .claimed)
        try store.saveRun(run)

        let files = ["jobs/weekly-digest/job.json", "jobs/weekly-digest/prompt.md", "runs/weekly-digest/\(run.id)/run.json"]
            .map { store.home.appending(path: $0) }
        let before = try files.map { try Data(contentsOf: $0) }
        let readers = try files.map { try FileHandle(forReadingFrom: $0) }
        defer { for reader in readers { try? reader.close() } }

        _ = try store.editJob(jobID, prompt: "Write the digest, and list every change.", now: started, calendar: utcCalendar) {
            $0.name = "Weekly digest with changes"
        }
        run.ending = .init(at: started.addingTimeInterval(60), outcome: .succeeded(summary: "Wrote the digest."))
        try store.saveRun(run)

        #expect(try readers.map { try $0.readToEnd() ?? Data() } == before)
        #expect(try store.loadJob(jobID).settings.name == "Weekly digest with changes")
        #expect(try store.loadPrompt(jobID) == "Write the digest, and list every change.")
        #expect(try store.loadRun(run.id, of: jobID) == run)
    }
}
