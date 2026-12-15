import Foundation

/// What a job runs. A command job runs no agent: its prompt.md holds a shell command, which `/bin/sh -c` runs.
public enum Agent: String, CaseIterable, Sendable {
    case claude
    case codex
    case command

    public init(parsing raw: String) throws {
        guard let agent = Agent(rawValue: raw) else { throw JugiError.unknownAgent(raw) }
        self = agent
    }

    /// The cases that run an agent, which `--agent` takes. `--command` makes a command job.
    public static let agents = allCases.filter { $0 != .command }
}

/// The fields a person chooses. `Job` adds the state that commands move: `enabled` and `armedAt`.
public struct JobSettings: Equatable, Sendable {
    public var name: String
    public var schedule: CronSchedule
    public var agent: Agent = .claude
    public var model: String?
    public var effort: String?
    public var cwd: String
    public var env: [String: String] = [:]
    public var permission: String?
    public var extraArgs: [String] = []
    public var precheck: String?
    public var timeoutMinutes = 60
    public var catchUpMinutes = 720
    public var historyDays = 30
    /// The full logs of a run stay this many days, and its `run.json` stays `historyDays`. A value above `historyDays`
    /// keeps the logs as long as the run folder.
    public var logDays = 7

    /// `addJob` names a job after its id when `name` is empty.
    public init(name: String = "", schedule: CronSchedule, cwd: String) {
        self.name = name
        self.schedule = schedule
        self.cwd = cwd
    }

    /// Removes an environment variable. A name the job does not have is refused, since it is most likely a typo.
    public mutating func unsetEnv(_ key: String) throws {
        guard env.removeValue(forKey: key) == nil else { return }
        let names = env.keys.sorted()
        throw JugiError.invalidSetting(
            field: "env",
            problem: "The job has no environment variable \(key). "
                + (names.isEmpty ? "It has none." : "It has \(names.joined(separator: ", ")).")
        )
    }

    /// Trims the name, turns empty optional strings into nil, and rejects values no run could use.
    public func checked() throws -> JobSettings {
        var settings = self
        settings.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !settings.name.isEmpty else {
            throw JugiError.invalidSetting(field: "name", problem: "The name is empty. Give the job a name.")
        }
        settings.model = model.trimmedNonEmpty
        settings.effort = effort.trimmedNonEmpty
        settings.permission = permission.trimmedNonEmpty
        settings.precheck = precheck.nonEmpty
        if agent == .command {
            let agentOnly = [
                ("model", "model", settings.model != nil),
                ("effort", "effort", settings.effort != nil),
                ("permission", "permission mode", settings.permission != nil),
                ("extraArgs", "extra arguments", !extraArgs.isEmpty),
            ]
            for (field, words, isSet) in agentOnly where isSet {
                throw JugiError.invalidSetting(field: field, problem: "A command job runs no agent, so it takes no \(words).")
            }
        }
        guard cwd.hasPrefix("/") else {
            throw JugiError.invalidSetting(field: "cwd", problem: "The working folder '\(cwd)' is not an absolute path.")
        }
        for key in env.keys.sorted() where !isVariableName(key) {
            throw JugiError.invalidSetting(
                field: "env",
                problem: "'\(key)' is not a valid environment variable name. Use letters, digits, and underscores, and do not start with a digit."
            )
        }
        for (field, value) in [
            ("timeoutMinutes", timeoutMinutes), ("catchUpMinutes", catchUpMinutes), ("historyDays", historyDays), ("logDays", logDays),
        ] where value < 1 {
            throw JugiError.invalidSetting(field: field, problem: "\(field) must be at least 1, but it is \(value).")
        }
        return settings
    }
}

extension JobSettings {
    /// The working folder written for `typed`, by `jugi add`, `jugi edit`, and the menu bar app's form alike: a leading
    /// `~` is the home folder, a relative path is relative to `folder`, or kept relative without one, and the path is
    /// standardized, which drops `.`, `..`, a slash at the end, and a leading `/private` when the rest of the path exists.
    public static func workingFolder(_ typed: String, relativeTo folder: URL?) -> String {
        let path = (typed as NSString).expandingTildeInPath
        guard path.hasPrefix("/") || folder != nil else { return path }
        return URL(fileURLWithPath: path, relativeTo: folder).standardizedFileURL.path
    }
}

public struct Job: Equatable, Sendable {
    public let id: JobID
    public var enabled: Bool
    /// When a person last created, paused, resumed, or rescheduled the job. Fire times and runs before it do not count.
    public var armedAt: Date
    public var settings: JobSettings

    public init(id: JobID, enabled: Bool, armedAt: Date, settings: JobSettings) {
        self.id = id
        self.enabled = enabled
        self.armedAt = armedAt
        self.settings = settings
    }
}

private func isVariableName(_ key: String) -> Bool {
    let bytes = key.utf8
    guard let first = bytes.first, !first.isDigit else { return false }
    return bytes.allSatisfy { $0.isDigit || $0.isLowercase || $0.isUppercase || $0 == UInt8(ascii: "_") }
}

extension Optional<String> {
    var nonEmpty: String? {
        guard let self, !self.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return self
    }

    var trimmedNonEmpty: String? {
        guard let text = self?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
