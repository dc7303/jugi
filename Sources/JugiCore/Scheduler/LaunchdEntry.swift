import CryptoKit
import Foundation

/// The launchd entry that runs `jugi tick` every minute for one jugi home. It is a value: building one writes and
/// loads nothing.
public struct LaunchdEntry: Equatable, Sendable {
    public static let defaultLabel = "io.github.dc7303.jugi.tick"
    /// The variable that holds the entry's id. launchd gives it to each tick, and the tick writes it into the heartbeat.
    public static let idVariable = "JUGI_ENTRY_ID"

    public let label: String
    /// The jugi executable, started as `<program> tick`.
    public let program: String
    /// `JUGI_ENTRY_ID` when the entry has an id, and `JUGI_HOME` for a home other than the default, so the tick reads
    /// the same home.
    public let environment: [String: String]
    public let standardErrorPath: String

    /// `id` tells the ticks of this entry from all others. `jugi scheduler on` gives each entry it writes a new one.
    public init(home: URL, userHome: URL, program: String, id: String? = nil) {
        let store = Store(home: home)
        var environment = Self.isDefault(home, userHome: userHome) ? [:] : ["JUGI_HOME": store.home.path]
        environment[Self.idVariable] = id
        self.init(
            label: Self.label(home: home, userHome: userHome),
            program: program,
            environment: environment,
            standardErrorPath: store.tickLog.path
        )
    }

    public var id: String? { environment[Self.idVariable] }

    private init(label: String, program: String, environment: [String: String], standardErrorPath: String) {
        self.label = label
        self.program = program
        self.environment = environment
        self.standardErrorPath = standardErrorPath
    }

    /// The default label for `<user home>/.jugi`. Any other home adds `.` and the first 8 hexadecimal digits of the
    /// SHA-256 of its path as `Store` spells it, so a second home never shares the default entry.
    public static func label(home: URL, userHome: URL) -> String {
        guard !isDefault(home, userHome: userHome) else { return defaultLabel }
        // Swift compares strings by canonical equivalence, so hash one normalization form to agree with `isDefault`.
        let path = Store(home: home).home.path.precomposedStringWithCanonicalMapping
        let digest = SHA256.hash(data: Data(path.utf8))
        return defaultLabel + "." + digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    public static func file(home: URL, userHome: URL) -> URL {
        userHome.appending(components: "Library", "LaunchAgents", "\(label(home: home, userHome: userHome)).plist")
    }

    private static func isDefault(_ home: URL, userHome: URL) -> Bool {
        let defaultHome = Store.home(environment: [:], userHome: userHome, currentDirectory: userHome)
        return Store(home: home).home.path == Store(home: defaultHome).home.path
    }

    public var propertyList: Data {
        var entry: [String: Any] = [
            "Label": label,
            "ProgramArguments": [program, "tick"],
            "StartCalendarInterval": [String: Any](),
            "AbandonProcessGroup": true,
            "RunAtLoad": true,
            // The priority of a process started from a terminal. With Standard, runs were starved while other work kept
            // every core busy, and Background also confines them to the efficiency cores.
            "ProcessType": "Interactive",
            "StandardErrorPath": standardErrorPath,
        ]
        if !environment.isEmpty { entry["EnvironmentVariables"] = environment }
        // Serialization fails only for values a property list cannot hold, and these are strings, booleans, and collections.
        return try! PropertyListSerialization.data(fromPropertyList: entry, format: .xml, options: 0)
    }

    /// Reads the keys that vary between entries. The others are not checked.
    public init(propertyList data: Data) throws {
        guard let entry = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Invalid("It is not a property list that holds a dictionary.")
        }
        guard let label = entry["Label"] as? String else { throw Invalid("Label is missing or is not a string.") }
        guard let arguments = entry["ProgramArguments"] as? [String], arguments.count == 2, arguments[1] == "tick" else {
            throw Invalid("ProgramArguments is not a program followed by tick.")
        }
        let environment = entry["EnvironmentVariables"] ?? [String: String]()
        guard let environment = environment as? [String: String] else {
            throw Invalid("EnvironmentVariables is not a dictionary of strings.")
        }
        guard let log = entry["StandardErrorPath"] as? String else {
            throw Invalid("StandardErrorPath is missing or is not a string.")
        }
        self.init(label: label, program: arguments[0], environment: environment, standardErrorPath: log)
    }
}

extension Store {
    /// The entry file of this home, or nil when there is none.
    public func launchdEntry(userHome: URL) throws -> LaunchdEntry? {
        let file = LaunchdEntry.file(home: home, userHome: userHome)
        guard let data = try Files.read(file) else { return nil }
        do {
            return try LaunchdEntry(propertyList: data)
        } catch {
            throw JugiError.invalidFile(path: file.path, problem: "\(error)")
        }
    }

    var schedulerFolder: URL { home.appending(component: "scheduler", directoryHint: .isDirectory) }

    public var tickLog: URL { schedulerFolder.appending(component: "tick.log") }
}
