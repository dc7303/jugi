import JugiCore

/// A message at the top of the panel about something that went wrong.
public struct Banner: Equatable, Sendable {
    /// An action that the panel or the Settings window starts. A banner about one that failed goes away when the same
    /// action succeeds.
    public enum Action: Hashable, Sendable {
        /// Turning notifications on or off, or posting one.
        case notifications
        case openAtLogin
        case scheduler(RunStarter.SchedulerChange)
        case run(JobID)
        case stop(JobID)
        case pause(JobID)
        case resume(JobID)
        case edit(JobID)
        case delete(JobID)
        case openConversation(JobID)
        case chooseTerminal
        /// Changing how the panel is arranged.
        case arrange
    }

    public let text: String
    /// nil for a message that no action can clear, such as a folder the app cannot watch.
    public let action: Action?

    public init(_ text: String, about action: Action? = nil) {
        self.text = text
        self.action = action
    }

    /// The banner that stays after `action` succeeded.
    public func after(_ action: Action) -> Banner? {
        self.action == action ? nil : self
    }
}

extension Banner {
    /// What the panel says when Stop run did not stop the run of the job named `name`.
    public static func stopFailed(_ error: any Error, name: String, id: JobID) -> Banner {
        let text = switch error {
        case StopError.stillRunning(_, let waited):
            "\(name) is still running \(waited.components.seconds) seconds after Stop run. Choose Stop run again to wait longer."
        case StopError.notItsRun(_, let holder):
            "jugi did not stop \(name), because process \(holder), which holds the job's lock, is not the run that jugi started."
        case StopError.cannotSignal(_, _, let problem):
            "jugi could not stop the run of \(name): \(problem)."
        default:
            "\(error)"
        }
        return Banner(text, about: .stop(id))
    }

    /// What the panel says when Delete did not delete the job named `name`. A job that is running points to Stop run.
    public static func deleteFailed(_ error: any Error, name: String, id: JobID) -> Banner {
        guard case JugiError.jobRunning = error else { return Banner("\(error)", about: .delete(id)) }
        return Banner("\(name) is running, so jugi did not delete it. Choose Stop run in its menu, then delete it.", about: .delete(id))
    }
}
