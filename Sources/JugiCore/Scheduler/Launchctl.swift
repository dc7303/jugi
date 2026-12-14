import Foundation

public enum LaunchdState: Equatable, Sendable {
    /// `lastEnd` is nil when no tick has ended since the entry was loaded, or when launchctl did not say.
    case loaded(lastEnd: TickEnd?)
    case notLoaded
    case unknown(String)
}

/// How the last tick that launchd started ended. launchctl prints only the last end.
public enum TickEnd: Equatable, Sendable {
    case exited(Int32)
    /// A signal ended it, such as when the tick crashed. `name` is what launchctl calls the signal, such as `Abort trap`.
    case signal(Int32, name: String)
}

public protocol Launchctl {
    /// Loads an entry file. launchd refuses a label that is already loaded.
    func bootstrap(_ file: URL) throws
    /// Unloads a label, and returns false when it was not loaded.
    func bootout(_ label: String) throws -> Bool
    func state(_ label: String) -> LaunchdState
}

public struct LaunchctlError: Error, Equatable, CustomStringConvertible {
    public let arguments: [String]
    public let status: Int32
    public let output: String

    public var description: String {
        // Not passed on: launchctl's advice to run it again as root, which would leave files in the home that only
        // root can change.
        let said = output.split(separator: "\n").filter { $0.range(of: "as root", options: .caseInsensitive) == nil }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(shellCommand(["launchctl"] + arguments)) failed with exit code \(status)" + (said.isEmpty ? "." : ": \(said)")
    }
}

/// launchctl did not exit within its time limit, so jugi stopped it.
public struct LaunchctlTimeout: Error, Equatable, CustomStringConvertible {
    public let arguments: [String]
    public let limit: Duration

    public var description: String {
        "\(shellCommand(["launchctl"] + arguments)) did not answer within \(limit.inSeconds), so jugi stopped it."
    }
}

/// Runs `/bin/launchctl`. Apple does not promise the text of `launchctl print`, so only its exit code decides whether
/// a label is loaded, and the last exit code read from its text is a best effort.
public struct SystemLaunchctl: Launchctl, Sendable {
    private let domain = "gui/\(getuid())"
    private let executable: String
    private let children: RunningChildren?
    /// A call took at most 86 ms with two busy loops per core, so one that has not answered within 10 seconds is stuck.
    let limit: Duration
    /// How long a call that ran out of time has to end after SIGTERM, before SIGKILL.
    static let stopGrace: Duration = .seconds(1)

    /// With `children`, each call is recorded there while it runs, so that a process that quits can stop it.
    public init(children: RunningChildren? = nil) {
        self.init(executable: "/bin/launchctl", limit: .seconds(10), children: children)
    }

    init(executable: String, limit: Duration, children: RunningChildren? = nil) {
        self.executable = executable
        self.limit = limit
        self.children = children
    }

    public func bootstrap(_ file: URL) throws {
        let arguments = ["bootstrap", domain, file.path]
        let (status, output) = try call(arguments)
        guard status == 0 else { throw LaunchctlError(arguments: arguments, status: status, output: output) }
    }

    public func bootout(_ label: String) throws -> Bool {
        let arguments = ["bootout", "\(domain)/\(label)"]
        let (status, output) = try call(arguments)
        switch status {
        case 0: return true
        case ESRCH, notFound: return false
        default: throw LaunchctlError(arguments: arguments, status: status, output: output)
        }
    }

    public func state(_ label: String) -> LaunchdState {
        let arguments = ["print", "\(domain)/\(label)"]
        do {
            let (status, output) = try call(arguments)
            switch status {
            case 0: return .loaded(lastEnd: lastEnd(printed: output))
            case notFound: return .notLoaded
            default: return .unknown(LaunchctlError(arguments: arguments, status: status, output: output).description)
            }
        } catch {
            return .unknown("\(error)")
        }
    }

    /// launchctl's exit code for a label that the domain does not have.
    private let notFound: Int32 = 113

    /// The supervisor stops the call at the limit, and it does not wait for the end of the output, which a child of
    /// launchctl could keep open.
    private func call(_ arguments: [String]) throws -> (status: Int32, output: String) {
        let command = ChildCommand(
            executable: executable, arguments: arguments, environment: ProcessInfo.processInfo.environment, workingFolder: "/",
            output: .capture, errors: nil
        )
        let result = try Supervisor(stopGrace: Self.stopGrace, watchingSignals: false, children: children).run(command, limit: limit)
        guard result.stoppedBy == nil else { throw LaunchctlTimeout(arguments: arguments, limit: limit) }
        let status = switch result.status {
        case .code(let code): code
        case .signal(let signal): 128 + signal
        }
        return (status, String(decoding: result.output, as: UTF8.self))
    }
}

/// Reads `last exit code = 1`, `last exit code = 78: EX_CONFIG`, or `last terminating signal = Abort trap: 6`.
/// `last exit code = (never exited)` means that no tick has ended.
func lastEnd(printed: String) -> TickEnd? {
    for line in printed.split(separator: "\n") {
        let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { continue }
        if parts[0] == "last exit code" {
            return parts[1].split(separator: ":", maxSplits: 1).first.flatMap { Int32($0) }.map(TickEnd.exited)
        }
        if parts[0] == "last terminating signal", let colon = parts[1].lastIndex(of: ":"),
            let signal = Int32(parts[1][colon...].dropFirst().trimmingCharacters(in: .whitespaces)) {
            return .signal(signal, name: String(parts[1][..<colon]))
        }
    }
    return nil
}
