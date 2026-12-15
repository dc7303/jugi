import Foundation
import JugiCore
import Testing

private let addedAt = utc("2026-12-08T09:00:00Z")
private let jobID = try! JobID("daily-report")
private let sre = HeadingID("sre")!

private func add(_ id: JobID = jobID, under heading: HeadingID?, to store: Store, in folder: URL) throws {
    let settings = JobSettings(name: "Daily report", schedule: .daily(at: try TimeOfDay(parsing: "10:00")), cwd: folder.path)
    _ = try store.addJob(id, settings: settings, prompt: "Summarize yesterday.", under: heading, now: addedAt, calendar: utcCalendar)
}

private func placeFile(of id: JobID = jobID, in store: Store) -> URL {
    store.home.appending(path: "jobs/\(id.rawValue)/place.json")
}

@Test func aJobAddedUnderAHeadingAsksForItInItsOwnPrivateFile() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try add(under: sre, to: store, in: folder)
        #expect(store.requestedHeading(of: jobID) == sre)
        #expect(try String(contentsOf: placeFile(in: store), encoding: .utf8) == "{\n  \"heading\": \"sre\"\n}\n")
        let mode = try FileManager.default.attributesOfItem(atPath: placeFile(in: store).path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
    }
}

@Test func aJobAddedWithoutAHeadingHasNoRequest() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try add(under: nil, to: store, in: folder)
        #expect(!FileManager.default.fileExists(atPath: placeFile(in: store).path))
        #expect(store.requestedHeading(of: jobID) == nil)
    }
}

@Test func anAddThatFailsLeavesNoRequest() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try add(under: nil, to: store, in: folder)
        #expect(throws: JugiError.jobExists(jobID)) { try add(under: sre, to: store, in: folder) }
        #expect(store.requestedHeading(of: jobID) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.home.appending(component: "jobs").path) == [jobID.rawValue])
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.home.appending(path: "jobs/\(jobID.rawValue)").path).sorted() == ["job.json", "prompt.md"])
    }
}

@Test(arguments: ["", "not JSON", "[]", #"{"heading": 3}"#, #"{"heading": ""}"#, #"{"place": "sre"}"#])
func aRequestThatCannotBeReadCountsAsNone(_ text: String) throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try add(under: nil, to: store, in: folder)
        try write(text, to: placeFile(in: store))
        #expect(store.requestedHeading(of: jobID) == nil)
    }
}

@Test func aRequestThatIsAFolderCountsAsNone() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        try add(under: nil, to: store, in: folder)
        try FileManager.default.createDirectory(at: placeFile(in: store), withIntermediateDirectories: true)
        #expect(store.requestedHeading(of: jobID) == nil)
    }
}
