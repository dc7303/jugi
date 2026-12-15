import Foundation

public enum JugiError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidJobID(String)
    case unknownAgent(String)
    case invalidTimeOfDay(String)
    case invalidSetting(field: String, problem: String)
    case scheduleNeverFires(String)
    case emptyPrompt
    case emptyCommand
    case missingPrompt(JobID)
    case jobExists(JobID)
    case jobNotFound(JobID)
    case jobRunning(JobID)
    case changedWhileRemoving(JobID)
    case invalidFile(path: String, problem: String)
    case newerFile(path: String, schemaVersion: Int)
    case refusedToWrite(path: String, problem: String)
    case fileSystem(path: String, problem: String)

    public var description: String {
        switch self {
        case .invalidJobID(let raw):
            "'\(raw)' is not a valid job id. Use lowercase letters, digits, and hyphens, start with a letter or digit, and keep it to 63 characters, such as daily-report."
        case .unknownAgent(let raw):
            "'\(raw)' is not a known agent. Use \(Agent.agents.map(\.rawValue).joined(separator: " or "))."
        case .invalidTimeOfDay(let raw):
            "'\(raw)' is not a time of day. Use HH:MM on a 24-hour clock, such as 09:30."
        case .invalidSetting(_, let problem):
            problem
        case .scheduleNeverFires(let expression):
            "The schedule '\(expression)' never fires. Check the day-of-month and month fields."
        case .emptyPrompt:
            "The prompt is empty. Give the job a prompt."
        case .emptyCommand:
            "The command is empty. Give the job a command."
        case .missingPrompt(let id):
            "The job \(id) has no prompt.md. Give it a prompt with jugi edit \(id) --prompt <text>."
        case .jobExists(let id):
            "A job named \(id) already exists. Change it with jugi edit \(id), or remove it with jugi rm \(id)."
        case .jobNotFound(let id):
            "There is no job named \(id). Run jugi list to see the jobs."
        case .jobRunning(let id):
            "\(id) is running. Wait for the run to finish, then try again."
        case .changedWhileRemoving(let id):
            "New files of \(id) appeared while jugi was removing it. Run jugi rm \(id) again to remove what is left."
        case .invalidFile(let path, let problem):
            "\(path): \(problem) Fix the file by hand, or remove it."
        case .newerFile(let path, let version):
            "\(path) was written by a newer jugi (schema version \(version); this jugi reads up to \(currentSchemaVersion)). Update jugi."
        case .refusedToWrite(let path, let problem):
            "jugi did not write \(path), because it could not read the result back: \(problem) Report this as a bug in jugi."
        case .fileSystem(let path, let problem):
            "\(path): \(problem)"
        }
    }
}

/// The newest `schemaVersion` this build reads and the one it writes.
public let currentSchemaVersion = 1
