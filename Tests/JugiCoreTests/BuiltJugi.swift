import Foundation
@testable import JugiCore
import Testing

/// The jugi executable that the build put beside this test bundle, or a copy of it, run on a test's own home. A test that
/// stops a run needs it, because a stop signals only a process that started from an executable named jugi.
struct BuiltJugi {
    let home: URL
    let program: URL

    init(home: URL, program: URL = BuiltJugi.built) {
        precondition(home.path.hasPrefix(FileManager.default.temporaryDirectory.path), "a test's jugi runs only on a temporary home")
        self.home = home
        self.program = program
    }

    static let built: URL = {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let image = info.dli_fname else { return URL(fileURLWithPath: "/jugi-not-found") }
        var bundle = URL(fileURLWithPath: String(cString: image))
        while bundle.pathExtension != "xctest", bundle.pathComponents.count > 1 { bundle.deleteLastPathComponent() }
        return bundle.deletingLastPathComponent().appending(component: "jugi")
    }()

    /// Only what jugi reads, with the home always set, so that no command reaches the home that jugi reads by default.
    private var environment: [String: String] { ["JUGI_HOME": home.path, "PATH": "/usr/bin:/bin"] }

    /// Runs jugi to its end.
    func run(_ arguments: String...) throws -> (status: Int32, output: String, errors: String) {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        let complained = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: printed, as: UTF8.self), String(decoding: complained, as: UTF8.self))
    }

    /// Starts jugi in this process's group, as a shell starts a command, with both its outputs in `log`.
    func start(_ arguments: [String], log: URL) throws -> StartedJugi {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var all = ~sigset_t(0)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t(0)
        posix_spawnattr_setsigmask(&attributes, &none)

        let argv = ([program.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, program.path, &actions, &attributes, argv, envp)
        guard code == 0 else { throw Failure("could not start \(program.path): \(String(cString: strerror(code)))") }
        return StartedJugi(pid: pid, log: log)
    }
}

/// A jugi that a test started and has not reaped yet, so its pid names it and no other process.
final class StartedJugi {
    let pid: pid_t
    let log: URL
    private var exit: Int32?
    private var reaped = false

    init(pid: pid_t, log: URL) {
        self.pid = pid
        self.log = log
    }

    /// What it printed so far.
    var printed: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }

    var isRunning: Bool { !reaped && !reap(waiting: false) }

    /// Its exit code once it has ended within `limit`, or nil when it runs on or a signal ended it.
    func wait(limit: Duration = Fake.stopBound) -> Int32? {
        let deadline = ContinuousClock.now + limit
        while !reaped, !reap(waiting: false), ContinuousClock.now < deadline { usleep(10_000) }
        return exit
    }

    /// Ends it with SIGTERM, as a test that failed halfway must, and reaps it.
    func end() {
        guard !reaped else { return }
        kill(pid, SIGTERM)
        if wait(limit: .seconds(30)) == nil, !reaped {
            kill(pid, SIGKILL)
            _ = reap(waiting: true)
        }
    }

    private func reap(waiting: Bool) -> Bool {
        var status: Int32 = 0
        let result = waitpid(pid, &status, waiting ? 0 : WNOHANG)
        guard result == pid else { return false }
        reaped = true
        exit = status & 0x7f == 0 ? (status >> 8) & 0xff : nil
        return true
    }
}

/// A command job on a home of its own, for runs that the built jugi starts. Its command and its precheck write their
/// pids to `command.pid` and `precheck.pid` in the folder, and the command then sleeps until something stops it.
struct StopFixture {
    let folder: URL
    let id = try! JobID("daily-report")
    /// The jugi that starts the job's runs.
    var program = BuiltJugi.built
    var home: URL { folder.appending(component: "home", directoryHint: .isDirectory) }
    var store: Store { Store(home: home) }
    var jugi: BuiltJugi { BuiltJugi(home: home, program: program) }

    init(in folder: URL, sleepingPrecheck: Bool = false, addedAt: Date = Date()) throws {
        self.folder = folder
        let work = folder.appending(component: "work", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        var settings = JobSettings(name: "Daily report", schedule: .hourly, cwd: work.path)
        settings.agent = .command
        if sleepingPrecheck { settings.precheck = "echo $$ > \(shellQuoted(folder.appending(component: "precheck.pid").path)); exec /bin/sleep 60" }
        let command = "echo $$ > \(shellQuoted(folder.appending(component: "command.pid").path)); exec /bin/sleep 60"
        _ = try store.addJob(id, settings: settings, prompt: command, now: addedAt, calendar: utcCalendar)
    }

    /// Starts `jugi run` of the job and waits until the step named `step`, `command` or `precheck`, has started.
    func startRun(_ options: String..., until step: String = "command") throws -> StartedJugi {
        let run = try jugi.start(["run", id.rawValue] + options, log: folder.appending(component: "run.log"))
        let deadline = ContinuousClock.now + Fake.stopBound
        while (try? pid(of: step)) == nil {
            guard run.isRunning, ContinuousClock.now < deadline else {
                run.end()
                throw Failure("the \(step) of the run did not start. jugi run printed: \(run.printed)")
            }
            usleep(20_000)
        }
        return run
    }

    /// The pid that the step wrote.
    func pid(of step: String) throws -> pid_t {
        let text = try String(contentsOf: folder.appending(component: "\(step).pid"), encoding: .utf8)
        guard let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw Failure("\(step).pid holds '\(text)'") }
        return pid
    }

    /// The record of the newest run.
    func newestRun() throws -> Run {
        guard let id = try store.runIDs(of: id).last, let run = try store.loadRun(id, of: self.id) else { throw Failure("no run was recorded") }
        return run
    }
}
