import Foundation
@testable import JugiCore
import Testing

/// The current user with a fake shell, whose home is `folder`. The shell runs `body`, which sees jugi's flags as
/// `$1` and `$2`, and then runs the command jugi gave it.
private func account(withShell body: String, in folder: URL) throws -> UserAccount {
    let shell = folder.appending(component: "shell")
    try executable(shell: """
        \(body)
        for last; do :; done
        /bin/sh -c "$last"
        """, at: shell)
    var account = try UserAccount.current()
    account.shell = shell.path
    account.home = folder.path
    return account
}

private func capture(_ account: UserAccount, caller: [String: String] = [:], limit: Duration = .seconds(30)) throws -> Result<(variables: [String: String], mode: String, interactiveProblem: String?), ShellProblem> {
    LoginShell(account: account, caller: caller, timeLimit: limit).capture(with: try Supervisor(stopGrace: .milliseconds(300), watchingSignals: false))
}

@Test func theEnvironmentIsReadOnlyBetweenTheMarkers() {
    let output = Data("Last login: today\nstart\0A=1\0B=x=y\0C=two\nlines\0NO_EQUALS\0=no-name\0end\0D=after\0".utf8)
    #expect(LoginShell.parse(output, start: "start", end: "end") == ["A": "1", "B": "x=y", "C": "two\nlines"])
    #expect(LoginShell.parse(Data("start\0A=1\0".utf8), start: "start", end: "end") == nil)
    #expect(LoginShell.parse(Data("end\0start\0A=1\0".utf8), start: "start", end: "end") == nil)
}

@Test func theShellStartsFromTheUserDatabaseInItsHomeWithNoInputAndOnlyTheCallersSSHAgent() throws {
    try withTemporaryFolder { folder in
        let account = try account(withShell: """
            echo "$1 $2" > flags
            if read -r line; then echo input > input; else echo none > input; fi
            pwd -P > cwd
            """, in: folder)
        let caller = ["SSH_AUTH_SOCK": "/tmp/agent.sock", "CLAUDECODE": "1", "PATH": "/caller/bin", "HOME": "/caller", "TMPDIR": "/caller/tmp/"]
        let (variables, mode, interactiveProblem) = try capture(account, caller: caller).get()

        #expect(mode == "\(account.shell) -l -i")
        #expect(interactiveProblem == nil)
        #expect(try String(contentsOf: folder.appending(component: "flags"), encoding: .utf8) == "-l -i\n")
        #expect(try String(contentsOf: folder.appending(component: "input"), encoding: .utf8) == "none\n")
        #expect(variables["HOME"] == account.home)
        #expect(variables["USER"] == account.name && variables["LOGNAME"] == account.name)
        #expect(variables["SHELL"] == account.shell)
        #expect(variables["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
        #expect(variables["SSH_AUTH_SOCK"] == "/tmp/agent.sock")
        #expect(variables["TMPDIR"] != "/caller/tmp/" && variables["TMPDIR"]?.hasPrefix("/") == true)
        #expect(variables["CLAUDECODE"] == nil)

        let withoutAgent = try capture(account, caller: ["CLAUDECODE": "1"]).get().variables
        #expect(withoutAgent["SSH_AUTH_SOCK"] == nil)
    }
}

@Test func aShellThatFailsAsAnInteractiveShellIsTriedAsALoginShellOnly() throws {
    try withTemporaryFolder { folder in
        let account = try account(withShell: #"if [ "$2" = -i ]; then echo 'no job control' >&2; exit 1; fi"#, in: folder)
        let (variables, mode, interactiveProblem) = try capture(account).get()
        #expect(mode == "\(account.shell) -l")
        #expect(interactiveProblem == "\(account.shell) -l -i exited with code 1 without printing its environment")
        #expect(variables["HOME"] == account.home)
    }
}

@Test func aShellThatHangsIsStoppedAtItsTimeLimitBothWays() throws {
    try withTemporaryFolder { folder in
        let account = try account(withShell: Fake.hangs, in: folder)
        let start = ContinuousClock.now
        guard case .failure(let problem) = try capture(account, limit: .milliseconds(500)) else {
            Issue.record("expected the shell to fail")
            return
        }
        #expect(ContinuousClock.now - start < Fake.stopBound, "jugi waited for the shell")
        #expect(problem.description == "\(account.shell) -l -i did not finish within 0.5 seconds; \(account.shell) -l did not finish within 0.5 seconds")
    }
}

@Test func aShellThatFailsBothWaysSaysWhatEachWayDid() throws {
    try withTemporaryFolder { folder in
        let account = try account(withShell: "echo 'Welcome'; exit 2", in: folder)
        guard case .failure(let problem) = try capture(account) else {
            Issue.record("expected the shell to fail")
            return
        }
        #expect(problem.description == "\(account.shell) -l -i exited with code 2 without printing its environment; \(account.shell) -l exited with code 2 without printing its environment")
    }
}

/// jugi keeps the first 4 MiB of what the shell prints and then closes the pipe, so the next write ends the shell, or
/// its last command, with SIGPIPE. zsh runs its last command in its own process and is stopped by the signal. sh
/// exits with code 141.
@Test(arguments: ["/bin/sh", "/bin/zsh"])
func aShellThatPrintsMoreThanJugiReadsSaysSo(shell: String) throws {
    try withTemporaryFolder { folder in
        let account = try account(withShell: """
            for last; do :; done
            /usr/bin/yes shellnoise | /usr/bin/head -c 5000000
            exec \(shell) -c "$last"
            """, in: folder)
        guard case .failure(let problem) = try capture(account) else {
            Issue.record("expected the shell to fail")
            return
        }
        #expect(problem.description == "\(account.shell) -l -i printed more than jugi reads before the end of its environment; \(account.shell) -l printed more than jugi reads before the end of its environment")
    }
}

/// A shell that ignores SIGPIPE is not stopped by the closed pipe. Its writes fail instead, its last command still
/// exits with code 0, and the message says how it ended, because jugi cannot tell that from any other failure.
@Test(arguments: ["/bin/sh", "/bin/zsh"])
func aShellThatIgnoresSIGPIPEAndPrintsMoreThanJugiReadsSaysHowItEnded(shell: String) throws {
    try withTemporaryFolder { folder in
        let account = try account(withShell: """
            trap '' PIPE
            for last; do :; done
            /usr/bin/yes shellnoise | /usr/bin/head -c 5000000 2>/dev/null
            exec \(shell) -c "$last"
            """, in: folder)
        guard case .failure(let problem) = try capture(account) else {
            Issue.record("expected the shell to fail")
            return
        }
        #expect(problem.description == "\(account.shell) -l -i exited with code 0 without printing its environment; \(account.shell) -l exited with code 0 without printing its environment")
    }
}

/// The user's real shell, with their real startup files.
@Test func theUsersOwnLoginShellGivesAPathAndNothingFromTheCaller() throws {
    setenv("JUGI_TEST_CALLER_ONLY", "1", 1)
    let account = try UserAccount.current()
    let result = LoginShell(account: account, caller: ProcessInfo.processInfo.environment, timeLimit: .seconds(20))
        .capture(with: try Supervisor(stopGrace: .seconds(1), watchingSignals: false))
    guard case .success(let captured) = result else {
        Issue.record("\(result)")
        return
    }
    #expect(captured.variables["PATH"]?.isEmpty == false)
    #expect(captured.variables["HOME"] == account.home)
    #expect(captured.variables["JUGI_TEST_CALLER_ONLY"] == nil)
}
