/// Every SF Symbol the app draws, each one present since macOS 11.
public enum Symbol: String, CaseIterable, Sendable {
    case clock
    case running = "clock.arrow.circlepath"
    case attention = "exclamationmark.triangle.fill"
    case failed = "xmark.octagon.fill"
    case paused = "pause.circle"
    case add = "plus"
    case more = "ellipsis.circle"
    case dismiss = "xmark.circle.fill"
}

extension Mark {
    public var symbol: Symbol {
        switch self {
        case .attention: .attention
        case .running: .running
        case .idle: .clock
        case .failed: .failed
        case .paused: .paused
        }
    }
}
