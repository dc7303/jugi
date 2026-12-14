public enum RunExitCode: Int32, Sendable {
    case succeeded = 0
    case failedOrTimedOut = 1
    case blocked = 2
    case nothingRan = 3

    public init(_ outcome: Outcome) {
        self = switch outcome {
        case .succeeded: .succeeded
        case .failed, .timedOut: .failedOrTimedOut
        case .blocked: .blocked
        case .skipped: .nothingRan
        }
    }
}
