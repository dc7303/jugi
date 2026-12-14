import Foundation
import JugiCore
import os

public struct RunStarter: Sendable {
    public let jugi: URL
    public let environment: [String: String]
    private let schedulerCommands = SchedulerCommands()

    public init(jugi: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.jugi = jugi
        self.environment = environment
    }

    @discardableResult
    public func run(_ id: JobID, onExit: @escaping @Sendable (Result<ExitStatus, StartError>) -> Void) throws(StartError) -> pid_t {
        let pid = try spawn(["run", id.rawValue])
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
        source.setEventHandler {
            let ending = reap(pid)
            source.cancel()
            onExit(ending)
        }
        source.resume()
        return pid
    }

    public enum SchedulerChange: String, Sendable {
        case on
        case off

        /// What the app says while the command runs.
        public var progress: String {
            let wait = "This can take up to \(RunStarter.schedulerLimit.components.seconds) seconds: jugi first waits for any change to automatic runs that is already under way"
            return switch self {
            case .on: "Turning on automatic runs. \(wait), then for macOS to load the launch file and for the first check that starts jobs on time."
            case .off: "Turning off automatic runs. \(wait), then for macOS to unload the launch file."
            }
        }

        var doing: String { self == .on ? "Turning on automatic runs" : "Turning off automatic runs" }
    }

    /// How long the app waits for jugi scheduler on or off. The longest on waits 40 seconds for another on or off of the
    /// home, then up to 32 seconds for two launchctl calls and the first tick, so past this the command is stuck.
    public static let schedulerLimit: Duration = .seconds(80)

    /// Runs `jugi scheduler on` or `jugi scheduler off` and waits for it to finish, so call it off the main thread. A
    /// command that runs past `limit` is stopped. However the command ends, every process left in its process group is
    /// stopped too.
    public func scheduler(_ change: SchedulerChange, limit: Duration = schedulerLimit) throws(StartError) {
        // Files instead of pipes, so that nothing the command leaves running can keep the app waiting for the end of its output.
        let printed = try deletedFile(), complained = try deletedFile()
        defer { close(printed); close(complained) }
        let pid = try schedulerCommands.start { () throws(StartError) in
            try spawn(["scheduler", change.rawValue], output: printed, errors: complained)
        }
        let inTime = waitForExit(pid, limit: limit)
        guard let ending = schedulerCommands.finish(pid) else { throw StartError("\(change.doing) was stopped because jugi quit.") }
        guard inTime else {
            throw StartError(
                "\(change.doing) did not finish within \(limit.components.seconds) seconds, so jugi stopped it. Try again in a minute. If it does not finish again, restart the Mac, then try again."
            )
        }
        switch ending {
        case .success(.code(0)):
            return
        case .success(let status):
            throw StartError(Self.ownWords(errors: text(of: complained), output: text(of: printed)) ?? "jugi scheduler \(change.rawValue) \(ended(status)).")
        case .failure(let error):
            throw StartError("jugi could not learn how jugi scheduler \(change.rawValue) ended: \(error).")
        }
    }

    /// Stops the `jugi scheduler` commands that run now with every process in their process groups, for an app that quits.
    public func stopSchedulerCommands() {
        schedulerCommands.stopAll()
    }

    /// What a command that failed said: its standard error from the argument parser's Error: prefix on, without it, or
    /// else the last line of its standard output. What jugi printed before the error, such as that it waited for another
    /// jugi scheduler on or off, no longer holds.
    static func ownWords(errors: String, output: String) -> String? {
        let errors = errors.trimmingCharacters(in: .whitespacesAndNewlines)
        if errors.hasPrefix("Error: ") { return String(errors.dropFirst("Error: ".count)) }
        if let error = errors.range(of: "\nError: ") { return String(errors[error.upperBound...]) }
        if !errors.isEmpty { return errors }
        return output.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Writes the conversation script and hands it to `open` with the terminal app that opens conversations, looked for
    /// now, because the app may have gone since the menu last looked. The script removes itself when it runs, so when
    /// `open` fails, this removes it.
    public func openConversation(
        home: URL, job: JobID, run: RunID, in folder: URL, terminals: TerminalLookup, with open: @Sendable (_ script: URL, _ app: URL) async throws -> Void
    ) async throws(StartError) {
        let opener = terminals.now().opener
        let script = try conversationScript(home: home, job: job, run: run, in: folder)
        do {
            try await open(script, opener.url)
        } catch {
            try? FileManager.default.removeItem(at: script)
            throw StartError("jugi could not open the conversation in \(opener.name): \(error.localizedDescription)")
        }
    }

    /// Opened with macOS, the script runs in the person's terminal app.
    public func conversationScript(home: URL, job: JobID, run: RunID, in folder: URL) throws(StartError) -> URL {
        let script = folder.appending(component: "jugi-open-\(job.rawValue)-\(UUID().uuidString).command")
        let text = """
            #!/bin/sh
            rm -f -- "$0"
            export JUGI_HOME=\(shellQuoted(home.path))
            exec \(openCommand(job: job, run: run))

            """
        guard FileManager.default.createFile(atPath: script.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o700]) else {
            throw StartError("jugi could not write \(script.path).")
        }
        return script
    }

    /// The command that continues the conversation, for pasting into any terminal: the jugi beside the app, which may
    /// not be on the PATH there, and the home when it is not the one that jugi reads by default.
    public func conversationCommand(home: URL, userHome: URL, job: JobID, run: RunID) -> String {
        let byDefault = Store.home(environment: [:], userHome: userHome, currentDirectory: userHome)
        let open = openCommand(job: job, run: run)
        return Store(home: home).home.path == Store(home: byDefault).home.path ? open : "JUGI_HOME=\(shellQuoted(home.path)) \(open)"
    }

    private func openCommand(job: JobID, run: RunID) -> String {
        shellCommand([jugi.path, "open", job.rawValue, run.rawValue])
    }

    public static func notice(name: String, id: JobID, ending: Result<ExitStatus, StartError>) -> String? {
        switch ending {
        case .failure(let error):
            return "jugi could not learn how the run of \(name) ended: \(error)."
        case .success(let status):
            switch status.code.flatMap(RunExitCode.init(rawValue:)) {
            case .succeeded, .failedOrTimedOut, .blocked: return nil
            case .nothingRan: return "\(name) did not start. It was already running, or it was just deleted."
            case nil: return "\(name) did not run: jugi run \(id.rawValue) \(ended(status))."
            }
        }
    }

    private func spawn(_ arguments: [String], output: Int32? = nil, errors: Int32? = nil) throws(StartError) -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        for (stream, file) in [(Int32(1), output), (2, errors)] {
            if let file {
                posix_spawn_file_actions_adddup2(&actions, file, stream)
            } else {
                posix_spawn_file_actions_addopen(&actions, stream, "/dev/null", O_WRONLY, 0)
            }
        }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var all = ~sigset_t(0)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t(0)
        posix_spawnattr_setsigmask(&attributes, &none)

        let argv = ([jugi.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, jugi.path, &actions, &attributes, argv, envp)
        guard code == 0 else { throw StartError("jugi could not start \(jugi.path): \(String(cString: strerror(code))).") }
        return pid
    }
}

public struct StartError: Error, Equatable, Sendable, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

private func ended(_ status: ExitStatus) -> String {
    switch status {
    case .code(let code): "ended with exit code \(code)"
    case .signal(let signal): "was stopped by signal \(signal)"
    }
}

private func reap(_ pid: pid_t) -> Result<ExitStatus, StartError> {
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 {
        guard errno == EINTR else { return .failure(StartError(String(cString: strerror(errno)))) }
    }
    return .success(exitStatus(status))
}

private final class SchedulerCommands: Sendable {
    private let leaders = OSAllocatedUnfairLock(initialState: Set<pid_t>())

    func start(_ spawn: @Sendable () throws(StartError) -> pid_t) throws(StartError) -> pid_t {
        try leaders.withLock { leaders in
            let started = Result(catching: spawn)
            if case .success(let pid) = started { leaders.insert(pid) }
            return started
        }.get()
    }

    func finish(_ pid: pid_t) -> Result<ExitStatus, StartError>? {
        leaders.withLock { leaders in leaders.remove(pid).map(stopGroup) }
    }

    func stopAll() {
        leaders.withLock { leaders in
            for pid in leaders { _ = stopGroup(pid) }
            leaders = []
        }
    }
}

/// The time the Mac sleeps does not count, since the process does not run then either.
private func waitForExit(_ pid: pid_t, limit: Duration) -> Bool {
    let deadline = SuspendingClock.now + limit
    while true {
        var info = siginfo_t()
        let result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
        if result == 0 ? info.si_pid == pid : errno != EINTR { return true }
        guard SuspendingClock.now < deadline else { return false }
        usleep(50_000)
    }
}

/// The leader is reaped last, because its process ID is the group's ID, which another process could get once it is reaped.
private func stopGroup(_ leader: pid_t) -> Result<ExitStatus, StartError> {
    // kill(_:_:) finds no process to signal when the group holds only processes that have ended.
    if kill(-leader, 0) == 0 {
        kill(-leader, SIGTERM)
        let deadline = SuspendingClock.now + .seconds(1)
        while kill(-leader, 0) == 0, SuspendingClock.now < deadline { usleep(20_000) }
        kill(-leader, SIGKILL)
    }
    return reap(leader)
}

private func deletedFile() throws(StartError) -> Int32 {
    var template = FileManager.default.temporaryDirectory.appending(component: "jugi-scheduler-XXXXXX").path.utf8CString
    let file = template.withUnsafeMutableBufferPointer { mkostemp($0.baseAddress!, O_CLOEXEC) }
    guard file >= 0 else { throw StartError("jugi could not make a file in the temporary folder: \(String(cString: strerror(errno))).") }
    template.withUnsafeBufferPointer { _ = unlink($0.baseAddress!) }
    return file
}

private func text(of file: Int32) -> String {
    guard lseek(file, 0, SEEK_SET) == 0, let data = try? FileHandle(fileDescriptor: file, closeOnDealloc: false).readToEnd() else { return "" }
    return String(decoding: data, as: UTF8.self)
}

private func exitStatus(_ status: Int32) -> ExitStatus {
    let signal = status & 0x7f
    return signal == 0 ? .code((status >> 8) & 0xff) : .signal(signal)
}
