import CryptoKit
import Foundation
import JugiCore
import Testing

private let userHome = URL(fileURLWithPath: "/example/user", isDirectory: true)
private let program = "/opt/example/bin/jugi"

private func home(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

private func keys(of entry: LaunchdEntry) throws -> [String: Any] {
    try #require(try PropertyListSerialization.propertyList(from: entry.propertyList, format: nil) as? [String: Any])
}

/// True only for the property list value `<true/>`, not for a number such as 1.
private func isTrue(_ value: Any?) -> Bool { (value as AnyObject?) === kCFBooleanTrue }

@Test func theEntryForTheDefaultHomeHasTheDefaultLabelAndTheKeysLaunchdNeeds() throws {
    let entry = LaunchdEntry(home: home("/example/user/.jugi"), userHome: userHome, program: program)
    #expect(entry.label == "io.github.dc7303.jugi.tick")
    #expect(LaunchdEntry.file(home: home("/example/user/.jugi"), userHome: userHome).path
        == "/example/user/Library/LaunchAgents/io.github.dc7303.jugi.tick.plist")

    let plist = try keys(of: entry)
    #expect(Set(plist.keys) == ["Label", "ProgramArguments", "StartCalendarInterval", "AbandonProcessGroup", "RunAtLoad", "ProcessType", "StandardErrorPath"])
    #expect(plist["Label"] as? String == "io.github.dc7303.jugi.tick")
    #expect(plist["ProgramArguments"] as? [String] == [program, "tick"])
    #expect((plist["StartCalendarInterval"] as? [String: Any])?.isEmpty == true)
    #expect(isTrue(plist["AbandonProcessGroup"]))
    #expect(isTrue(plist["RunAtLoad"]))
    #expect(plist["ProcessType"] as? String == "Interactive")
    #expect(plist["StandardErrorPath"] as? String == "/example/user/.jugi/scheduler/tick.log")
}

@Test func anotherHomeGetsASuffixedLabelAndSetsJugiHome() throws {
    let other = home("/srv/jugi-test")
    let entry = LaunchdEntry(home: other, userHome: userHome, program: program)
    // The suffix is the start of `printf '%s' /srv/jugi-test | shasum -a 256`.
    #expect(entry.label == "io.github.dc7303.jugi.tick.c736b643")
    #expect(LaunchdEntry.file(home: other, userHome: userHome).path
        == "/example/user/Library/LaunchAgents/io.github.dc7303.jugi.tick.c736b643.plist")

    let plist = try keys(of: entry)
    #expect(plist["Label"] as? String == "io.github.dc7303.jugi.tick.c736b643")
    #expect(plist["EnvironmentVariables"] as? [String: String] == ["JUGI_HOME": "/srv/jugi-test"])
    #expect(plist["StandardErrorPath"] as? String == "/srv/jugi-test/scheduler/tick.log")
}

@Test func spellingsOfOneHomeShareALabelAndOtherHomesDoNot() {
    func label(_ path: String) -> String { LaunchdEntry.label(home: home(path), userHome: userHome) }
    for spelling in ["/srv/jugi-test/", "/srv/./jugi-test", "/srv/other/../jugi-test", "//srv/jugi-test"] {
        #expect(label(spelling) == "io.github.dc7303.jugi.tick.c736b643", "\(spelling)")
    }
    // The suffix is the start of `printf '%s' /srv/jugi-other | shasum -a 256`.
    #expect(label("/srv/jugi-other") == "io.github.dc7303.jugi.tick.f4da3eb1")
    #expect(label("/srv/caf\u{E9}") == label("/srv/cafe\u{301}"))
    for spelling in ["/example/user/.jugi/", "/example/user/./.jugi", "/example/other/../user/.jugi"] {
        #expect(label(spelling) == "io.github.dc7303.jugi.tick", "\(spelling)")
    }
}

@Test func aHomeUnderPrivateKeepsItsLabelAndPathsWhetherOrNotItsFolderExists() throws {
    try withTemporaryFolder { folder in
        // A temporary folder's real path starts with /private, which a path that goes through the file system loses
        // while the folder exists.
        let real = try #require(realpath(folder.path, nil))
        defer { free(real) }
        let spelled = String(cString: real) + "/home"
        #expect(spelled.hasPrefix("/private/"))
        let suffix = SHA256.hash(data: Data(spelled.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        let label = "io.github.dc7303.jugi.tick.\(suffix)"
        let expected = [label, "/example/user/Library/LaunchAgents/\(label).plist", spelled, "\(spelled)/scheduler/tick.log", spelled, spelled]

        func observed() -> [String] {
            let fromEnvironment = Store.home(environment: ["JUGI_HOME": spelled + "/"], userHome: userHome, currentDirectory: userHome)
            let entry = LaunchdEntry(home: fromEnvironment, userHome: userHome, program: program)
            return [
                entry.label, LaunchdEntry.file(home: home(spelled), userHome: userHome).path, entry.environment["JUGI_HOME"] ?? "",
                entry.standardErrorPath, Store(home: home(spelled)).home.path, fromEnvironment.path,
            ]
        }
        #expect(observed() == expected, "before the folder exists")
        try FileManager.default.createDirectory(atPath: spelled, withIntermediateDirectories: false)
        #expect(observed() == expected, "while the folder exists")
        #expect(LaunchdEntry.label(home: home(folder.path + "/home"), userHome: userHome) != label, "a spelling through a link is another home")
        try FileManager.default.removeItem(atPath: spelled)
        #expect(observed() == expected, "after the folder is deleted")
    }
}

@Test(arguments: ["/srv/jugi test", #"/srv/"quoted" & <angled>"#, "/srv/주기/café", "/example/user/.jugi"])
func theEntryRoundTripsThroughAPropertyList(path: String) throws {
    let id = "0F3C2A51-6E0B-4C4E-9F2D-7A1B3C5D9E80"
    let entry = LaunchdEntry(home: home(path), userHome: userHome, program: path + "/bin/jugi", id: id)
    let read = try LaunchdEntry(propertyList: entry.propertyList)
    #expect(read == entry)
    #expect(read.id == id)
    #expect(entry.program == path + "/bin/jugi")
    #expect(entry.standardErrorPath == path + "/scheduler/tick.log")
    #expect(entry.environment == (path == "/example/user/.jugi" ? ["JUGI_ENTRY_ID": id] : ["JUGI_HOME": path, "JUGI_ENTRY_ID": id]))
}

@Test func aPropertyListThatIsNotAnEntryIsRefused() throws {
    let valid = try keys(of: LaunchdEntry(home: home("/srv/jugi-test"), userHome: userHome, program: program))
    func data(_ value: Any) throws -> Data { try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) }
    func changed(_ key: String, to value: Any?) throws -> Data {
        var entry = valid
        entry[key] = value
        return try data(entry)
    }
    #expect(try LaunchdEntry(propertyList: data(valid)).program == program)
    let refused = [
        Data("not a property list".utf8),
        try data([program, "tick"]),
        try changed("ProgramArguments", to: [String]()),
        try changed("ProgramArguments", to: [program]),
        try changed("ProgramArguments", to: [program, "run"]),
        try changed("Label", to: nil),
        try changed("StandardErrorPath", to: nil),
        try changed("EnvironmentVariables", to: ["JUGI_HOME": 1]),
    ]
    for data in refused {
        #expect(throws: (any Error).self) { try LaunchdEntry(propertyList: data) }
    }
}

@Test func theStoreReadsTheInstalledEntryOfItsHome() throws {
    try withTemporaryFolder { folder in
        let user = folder.appending(component: "user", directoryHint: .isDirectory)
        let store = Store(home: folder.appending(component: "home", directoryHint: .isDirectory))
        #expect(try store.launchdEntry(userHome: user) == nil)

        let entry = LaunchdEntry(home: store.home, userHome: user, program: program)
        let file = LaunchdEntry.file(home: store.home, userHome: user)
        try write(String(decoding: entry.propertyList, as: UTF8.self), to: file)
        #expect(try store.launchdEntry(userHome: user) == entry)

        try write("not a property list", to: file)
        let error = #expect(throws: JugiError.self) { try store.launchdEntry(userHome: user) }
        guard case .invalidFile(file.path, _) = error else {
            Issue.record("expected an error that names \(file.path), got \(String(describing: error))")
            return
        }
    }
}
