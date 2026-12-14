import Foundation
import JugiCore
import Testing

@Test(arguments: ["a", "7", "daily-report", "0-0", String(repeating: "a", count: 63)])
func validJobIDs(_ id: String) throws {
    #expect(try JobID(id).rawValue == id)
}

@Test(arguments: ["", "-report", "Daily", "daily_report", "daily report", "rapport-é", String(repeating: "a", count: 64)])
func invalidJobIDs(_ id: String) {
    #expect(throws: JugiError.invalidJobID(id)) { try JobID(id) }
}

@Test(arguments: [
    ("20261208T010000Z-s", true),
    ("20261208T010004Z-ab12", true),
    ("20261208T010000Z-", false),
    ("20261208T010000Z-S", false),
    ("20261208T010000Z-s.tmp", false),
    ("20261208T01000Z-s", false),
    ("2026120BT010000Z-s", false),
    ("20261208 010000Z-s", false),
    ("20261208T010000-s", false),
    (".lock", false),
])
func runIDs(_ id: String, valid: Bool) {
    #expect((RunID(id) != nil) == valid)
}

@Test(arguments: [("PATH", true), ("_private", true), ("gh_config_dir2", true), ("1PASSWORD", false), ("MY-VAR", false), ("", false), ("CAFÉ", false)])
func environmentVariableNames(_ key: String, valid: Bool) {
    var settings = JobSettings(name: "Names", schedule: .hourly, cwd: "/")
    settings.env = [key: "value"]
    #expect(((try? settings.checked()) != nil) == valid)
}
