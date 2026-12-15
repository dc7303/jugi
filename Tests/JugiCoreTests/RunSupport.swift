import Foundation
@testable import JugiCore
import Testing

/// A jugi home with one job, a fake login shell, and a fake `claude`, all in one temporary folder, so that a
/// runner test starts neither a real shell nor a real agent.
struct RunFixture {
    let folder: URL
    let id = try! JobID("daily-report")
    var home: URL { folder.appending(component: "home", directoryHint: .isDirectory) }
    var store: Store { Store(home: home) }
    var bin: URL { folder.appending(component: "bin", directoryHint: .isDirectory) }
    /// The job's working folder.
    var work: URL { folder.appending(component: "work", directoryHint: .isDirectory) }
    /// What the fake agent saw: `started`, `stdin`, `cwd`, `env`, and `greeting`.
    var seen: URL { folder.appending(component: "seen", directoryHint: .isDirectory) }
    var shell: URL { folder.appending(component: "shell") }

    static let addedAt = utc("2026-12-08T09:00:00Z")
    static let clock = utc("2026-12-08T10:00:30Z")
    static let prompt = "Summarize yesterday's pull requests."

    /// `login` and `agent` are shell code for `claude auth status` and for a run. `shell` is shell code the fake
    /// login shell runs before the command jugi gives it. `prompt` is the command of a command job.
    init(
        in folder: URL, login: String = Fake.loggedIn, agent: String = Fake.succeeds, shell: String = "", prompt: String = RunFixture.prompt,
        change: (inout JobSettings) -> Void = { _ in }
    ) throws {
        self.folder = folder
        for made in [bin, work, seen] { try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
        try executable(shell: """
            for last; do :; done
            export PATH=\(bin.path):/usr/bin:/bin SHELL_ONLY=from-shell GREETING=from-shell PWD=/elsewhere OLDPWD=/before SHLVL=7
            \(shell)
            /bin/sh -c "$last"
            """, at: self.shell)
        try executable(shell: """
            if [ "$1" = auth ]; then
            \(login)
            fi
            : > \(seen.path)/started
            /bin/cat > \(seen.path)/stdin
            /bin/pwd > \(seen.path)/cwd
            /usr/bin/env | /usr/bin/sed -n 's/^\\([A-Za-z_][A-Za-z0-9_]*\\)=.*/\\1/p' | /usr/bin/sort > \(seen.path)/env
            printf '%s' "$GREETING" > \(seen.path)/greeting
            \(agent)
            """, at: bin.appending(component: "claude"))
        var settings = JobSettings(name: "Daily report", schedule: .hourly, cwd: work.path)
        change(&settings)
        _ = try store.addJob(id, settings: settings, prompt: prompt, now: Self.addedAt, calendar: utcCalendar)
    }

    func runner(caller: [String: String] = [:], limits: RunLimits = RunFixture.limits) throws -> Runner {
        var account = try UserAccount.current()
        account.shell = shell.path
        return Runner(store: store, account: account, callerEnvironment: caller, now: { RunFixture.clock }, limits: limits)
    }

    /// Long enough that no step a test does not stop on purpose reaches its limit. The first start of a script
    /// written a moment ago can take seconds on a Mac whose malware scanner checks new files.
    static var limits: RunLimits {
        var limits = RunLimits()
        limits.shell = .seconds(30)
        limits.loginCheck = .seconds(30)
        limits.precheck = .seconds(30)
        limits.stopGrace = .milliseconds(300)
        limits.agent = .seconds(30)
        return limits
    }

    var agentStarted: Bool { FileManager.default.fileExists(atPath: seen.appending(component: "started").path) }

    func seen(_ name: String) throws -> String {
        try String(contentsOf: seen.appending(component: name), encoding: .utf8)
    }

    func file(_ file: RunFile, of run: RunID) throws -> String {
        try String(contentsOf: store.url(of: file, in: run, of: id), encoding: .utf8)
    }

    func status() throws -> JobStatus {
        try store.status(of: store.loadJob(id), now: Self.clock, calendar: utcCalendar)
    }

    /// The run's outcome, after checking that `run.json` on disk says the same as the report.
    func outcome(of report: RunReport) throws -> Outcome? {
        guard case .recorded(let run) = report else { return nil }
        #expect(try store.loadRun(run.id, of: id) == run)
        return run.outcome
    }
}

/// True once `pid` is gone, waiting up to ten seconds for it.
func processEnds(_ pid: Int32) -> Bool {
    for _ in 0..<1000 {
        if kill(pid, 0) != 0, errno == ESRCH { return true }
        usleep(10_000)
    }
    return false
}

/// The path that `/bin/pwd` prints for `url`, with every symbolic link resolved.
func realPath(_ url: URL) -> String {
    guard let resolved = realpath(url.path, nil) else { return url.path }
    defer { free(resolved) }
    return String(cString: resolved)
}

func executable(shell body: String, at url: URL) throws {
    try write("#!/bin/sh\n" + body + "\n", to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

/// Shell code for the fake agent, and the events it prints, written by hand with only the fields jugi reads.
enum Fake {
    static let loggedIn = #"echo '{"loggedIn": true, "email": "someone@example.com"}'; exit 0"#
    static let loggedOut = #"echo '{"loggedIn": false}'; exit 1"#

    static let initEvent = #"{"type":"system","subtype":"init","session_id":"session-1","mcp_servers":[{"name":"linear","status":"needs-auth"},{"name":"github","status":"connected"}]}"#

    static func result(isError: Bool = false, text: String = "", report: String? = nil, apiErrorStatus: Int? = nil, terminalReason: String = "completed") -> String {
        #"{"type":"result","is_error":\#(isError),"terminal_reason":"\#(terminalReason)","result":"\#(text)","structured_output":\#(report ?? "null"),"session_id":"session-1","total_cost_usd":0.25,"api_error_status":\#(apiErrorStatus.map(String.init) ?? "null")}"#
    }

    static func report(_ outcome: String, reason: String = "none", on: String = "", summary: String) -> String {
        #"{"outcome":"\#(outcome)","blocked_reason":"\#(reason)","blocked_on":"\#(on)","summary":"\#(summary)"}"#
    }

    /// Shell code for an agent or a login shell that runs until something stops it, far longer than `stopBound`.
    static let hangs = "exec /bin/sleep 300"
    /// A run or a step that its time limit or a signal stopped ends within this. A busy Mac checks each new script of
    /// a fixture when it first starts, which has taken 15 seconds a script, so the bound leaves room for that.
    static let stopBound = Duration.seconds(120)

    /// Shell code that prints these events, one per line.
    static func prints(_ events: String...) -> String {
        "printf '%s\\n' " + events.map { "'\($0)'" }.joined(separator: " ")
    }

    static let succeeds = prints(
        initEvent,
        #"{"type":"assistant","message":{"content":[{"type":"text","text":"Reading the pull requests."},{"type":"tool_use","name":"Bash","input":{"command":"gh pr list"}}]}}"#,
        result(text: "done", report: report("completed", summary: "Summarized 3 pull requests."))
    )
}
