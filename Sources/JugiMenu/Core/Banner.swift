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
