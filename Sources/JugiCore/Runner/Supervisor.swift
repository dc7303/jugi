import Foundation
import os

/// A child process to start: an absolute executable, its environment, and where its standard streams go.
struct ChildCommand {
    enum Input {
        case null
        case data(Data)
    }

    enum Output {
        case discard
        /// Created with mode 0600. It must not exist yet.
        case file(URL)
        /// Read into memory and never written anywhere. jugi keeps the first `captureLimit` bytes, then closes
        /// the pipe, so the child's next write fails.
        case capture
    }

    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var workingFolder: String
    var input: Input = .null
    var output: Output = .discard
    /// nil sends standard error where standard output goes.
    var errors: Output? = .discard
}

struct ChildResult {
    enum Stop: Equatable {
        case timeLimit
        case interrupt
    }

    var status: ExitStatus
    /// Set when jugi stopped the child.
    var stoppedBy: Stop?
    var output: Data
}

/// Starts child processes one at a time, each in a session of its own, and stops a whole group when
/// its time limit passes or when this process is asked to stop. While it watches signals, SIGINT, SIGTERM,
/// and SIGHUP do not end this process: they stop the running child, and `checkSignals()` reports them.
final class Supervisor {
    private(set) var interrupted = false
    private let queue: Int32
    private let stopGrace: Duration
    private let children: RunningChildren?
    private var savedActions: [(signal: Int32, action: sigaction)] = []

    /// With `children`, each child's process group is recorded there while it runs.
    init(stopGrace: Duration, watchingSignals: Bool, children: RunningChildren? = nil) throws {
        self.stopGrace = stopGrace
        self.children = children
        queue = kqueue()
        guard queue >= 0 else { throw Files.failure("kqueue") }
        guard watchingSignals else { return }
        for signal in [SIGINT, SIGTERM, SIGHUP] {
            // kqueue records a signal even when it is ignored, and only from when the filter is added.
            change(UInt(signal), filter: EVFILT_SIGNAL, flags: EV_ADD)
            var ignore = sigaction()
            ignore.__sigaction_u.__sa_handler = SIG_IGN
            var saved = sigaction()
            sigaction(signal, &ignore, &saved)
            savedActions.append((signal, saved))
        }
    }

    deinit {
        for (signal, action) in savedActions {
            var action = action
            sigaction(signal, &action, nil)
        }
        close(queue)
    }

    /// True once a watched signal has arrived, including one that arrived while no child was running.
    func checkSignals() -> Bool {
        var event = kevent()
        var zero = timespec()
        while kevent(queue, nil, 0, &event, 1, &zero) > 0 {
            if event.filter == Int16(EVFILT_SIGNAL) { interrupted = true }
        }
        return interrupted
    }

    /// Throws only when the child cannot be started. Whatever the child leaves in its process group is killed
    /// before this returns.
    func run(_ command: ChildCommand, limit: Duration) throws -> ChildResult {
        let child = try children?.start(command) ?? Child(command)
        defer { child.closeCapture() }
        if let capture = child.capture { change(UInt(capture), filter: EVFILT_READ, flags: EV_ADD) }

        // Adding the exit filter fails with ESRCH once the child has exited.
        var exited = !change(UInt(child.pid), filter: EVFILT_PROC, flags: EV_ADD | EV_ONESHOT, fflags: NOTE_EXIT)
        var stoppedBy: ChildResult.Stop?
        var deadline: ContinuousClock.Instant? = .now + limit
        func stop(_ cause: ChildResult.Stop) {
            if stoppedBy == nil {
                stoppedBy = cause
                child.signalGroup(SIGTERM)
                deadline = .now + stopGrace
            } else {
                child.signalGroup(SIGKILL)
                deadline = nil
            }
        }
        while !exited {
            // Looked at on every pass, because a child can keep events coming without end.
            if let deadline, deadline <= .now {
                stop(.timeLimit)
                continue
            }
            var event = kevent()
            let count: Int32
            if let deadline {
                var wait = timespec(deadline - .now)
                count = kevent(queue, nil, 0, &event, 1, &wait)
            } else {
                count = kevent(queue, nil, 0, &event, 1, nil)
            }
            if count < 0 {
                guard errno == EINTR else { throw Files.failure("kevent") }
            } else if count > 0 {
                switch Int32(event.filter) {
                case EVFILT_SIGNAL:
                    interrupted = true
                    if stoppedBy == nil { stop(.interrupt) }
                case EVFILT_READ:
                    child.readCapture()
                case EVFILT_PROC:
                    exited = true
                default:
                    break
                }
            }
        }
        // Before the reap, because until then no other process can take the child's pid, which is the group's id.
        children?.forget(child)
        child.signalGroup(SIGKILL)
        let status = child.reap()
        child.readCapture()
        return ChildResult(status: status, stoppedBy: stoppedBy, output: child.captured)
    }

    @discardableResult
    private func change(_ ident: UInt, filter: Int32, flags: Int32, fflags: UInt32 = 0) -> Bool {
        var change = kevent(ident: ident, filter: Int16(filter), flags: UInt16(flags), fflags: fflags, data: 0, udata: nil)
        return kevent(queue, &change, 1, nil, 0, nil) >= 0
    }
}

/// The process groups of the children that run now, so that a process that quits can stop them, as the menu bar app
/// stops the `launchctl` it waits for.
public final class RunningChildren: Sendable {
    private let groups = OSAllocatedUnfairLock(initialState: (leaders: Set<pid_t>(), stopped: false))

    public init() {}

    /// Stops every child's process group: SIGTERM, then SIGKILL a second later. A child is refused from then on.
    public func stopAll() {
        groups.withLock { groups in
            groups.stopped = true
            // kill(_:_:) finds no process to signal when the group holds only processes that have ended.
            let leaders = groups.leaders.filter { kill(-$0, SIGTERM) == 0 }
            let deadline = ContinuousClock.now + .seconds(1)
            while leaders.contains(where: { kill(-$0, 0) == 0 }), ContinuousClock.now < deadline { usleep(20_000) }
            for leader in leaders { kill(-leader, SIGKILL) }
        }
    }

    /// Starts the child while no stop can come between the start and the record.
    fileprivate func start(_ command: ChildCommand) throws -> Child {
        try groups.withLockUnchecked { groups in
            guard !groups.stopped else { throw Files.failure(command.executable, ECANCELED) }
            let child = try Child(command)
            groups.leaders.insert(child.pid)
            return child
        }
    }

    /// Called before the reap, after which another process can take the child's pid.
    fileprivate func forget(_ child: Child) {
        let leader = child.pid
        groups.withLock { _ = $0.leaders.remove(leader) }
    }
}

/// The most of a child's output that jugi keeps. A login shell hands its environment to the program that
/// prints it, so the environment fits in ARG_MAX, 1 MiB on macOS.
private let captureLimit = 4 << 20

/// One started child. The parent keeps only the read end of a capture pipe.
private final class Child {
    let pid: pid_t
    private(set) var capture: Int32?
    private(set) var captured = Data()

    init(_ command: ChildCommand) throws {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // The parent's copies of what the child gets. They are closed once the child has started, or failed to.
        var opened: [Int32] = []
        defer { opened.forEach { close($0) } }
        var captureEnd: Int32?

        func open(_ path: String, _ flags: Int32) throws -> Int32 {
            let descriptor = Darwin.open(path, flags | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw Files.failure(path) }
            opened.append(descriptor)
            return descriptor
        }
        func connect(_ output: ChildCommand.Output, to target: Int32) throws {
            switch output {
            case .discard:
                posix_spawn_file_actions_adddup2(&actions, try open("/dev/null", O_WRONLY), target)
            case .file(let url):
                posix_spawn_file_actions_adddup2(&actions, try open(url.path, O_WRONLY | O_CREAT | O_EXCL), target)
            case .capture:
                var ends: [Int32] = [0, 0]
                guard pipe(&ends) == 0 else { throw Files.failure("pipe") }
                for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
                _ = fcntl(ends[0], F_SETFL, O_NONBLOCK)
                captureEnd = ends[0]
                opened.append(ends[1])
                posix_spawn_file_actions_adddup2(&actions, ends[1], target)
            }
        }

        do {
            switch command.input {
            case .null:
                posix_spawn_file_actions_adddup2(&actions, try open("/dev/null", O_RDONLY), 0)
            case .data(let data):
                let file = try unlinkedFile(holding: data)
                opened.append(file)
                posix_spawn_file_actions_adddup2(&actions, file, 0)
            }
            try connect(command.output, to: 1)
            if let errors = command.errors {
                try connect(errors, to: 2)
            } else {
                posix_spawn_file_actions_adddup2(&actions, 1, 2)
            }
        } catch {
            if let captureEnd { close(captureEnd) }
            throw error
        }
        posix_spawn_file_actions_addchdir_np(&actions, command.workingFolder)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // A session of its own, so the child has no controlling terminal: an interactive shell that shares jugi's
        // terminal tries to take it over and is stopped. The child's group id is then its pid, as signalGroup needs.
        // SETSID fails with EPERM next to SETPGROUP. Also default signal handling, no blocked signals, only 0, 1, and 2.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var all = ~sigset_t(0)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t(0)
        posix_spawnattr_setsigmask(&attributes, &none)

        let argv = ([command.executable] + command.arguments).map { strdup($0) } + [nil]
        let envp = command.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, command.executable, &actions, &attributes, argv, envp)
        guard code == 0 else {
            if let captureEnd { close(captureEnd) }
            throw Files.failure(command.executable, code)
        }
        self.pid = pid
        capture = captureEnd
    }

    func signalGroup(_ signal: Int32) {
        kill(-pid, signal)
    }

    func reap() -> ExitStatus {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            guard errno == EINTR else { return .signal(SIGKILL) }
        }
        let signal = status & 0x7f
        return signal == 0 ? .code((status >> 8) & 0xff) : .signal(signal)
    }

    /// Reads what is in the pipe now. A grandchild may keep the pipe open after the child exits, so this
    /// never waits for the end of the stream. At the end, or at the limit, it closes the pipe, which kqueue
    /// would otherwise report as readable on every wait.
    func readCapture() {
        guard let capture else { return }
        var buffer = [UInt8](repeating: 0, count: 65536)
        while captured.count < captureLimit {
            let count = read(capture, &buffer, min(buffer.count, captureLimit - captured.count))
            if count > 0 {
                captured.append(contentsOf: buffer[..<count])
            } else if count < 0, errno == EINTR {
                continue
            } else if count < 0, errno == EAGAIN {
                return
            } else {
                break
            }
        }
        closeCapture()
    }

    func closeCapture() {
        if let capture { close(capture) }
        capture = nil
    }
}

/// Standard input from a file without a name, so nothing is left on disk once the child is done with it.
private func unlinkedFile(holding data: Data) throws -> Int32 {
    let folder = NSTemporaryDirectory()
    var template = Array((folder + "jugi-stdin.XXXXXX").utf8CString)
    let descriptor = template.withUnsafeMutableBufferPointer { mkostemp($0.baseAddress!, O_CLOEXEC) }
    guard descriptor >= 0 else { throw Files.failure(folder) }
    template.withUnsafeBufferPointer { _ = unlink($0.baseAddress!) }
    let wroteAll = data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let count = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
            if count < 0, errno != EINTR { return false }
            offset += max(count, 0)
        }
        return true
    }
    guard wroteAll, lseek(descriptor, 0, SEEK_SET) == 0 else {
        let error = Files.failure(folder)
        close(descriptor)
        throw error
    }
    return descriptor
}

extension timespec {
    init(_ duration: Duration) {
        let (seconds, attoseconds) = max(duration, .zero).components
        self.init(tv_sec: Int(seconds), tv_nsec: Int(attoseconds / 1_000_000_000))
    }
}
