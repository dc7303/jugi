import Foundation

/// The user a run belongs to, read from the user database so that no caller can change it.
public struct UserAccount: Equatable, Sendable {
    public var name: String
    public var home: String
    public var shell: String

    public init(name: String, home: String, shell: String) {
        self.name = name
        self.home = home
        self.shell = shell
    }

    public static func current() throws -> UserAccount {
        guard let entry = getpwuid(getuid()) else {
            throw JugiError.fileSystem(path: "/etc/passwd", problem: "The user database has no entry for user id \(getuid()).")
        }
        let shell = String(cString: entry.pointee.pw_shell)
        return UserAccount(
            name: String(cString: entry.pointee.pw_name),
            home: String(cString: entry.pointee.pw_dir),
            shell: shell.isEmpty ? "/bin/sh" : shell
        )
    }
}

/// The environment of one run. It never inherits the caller's environment, so a run started from a terminal,
/// from inside an agent's session, or by launchd gets the same variables.
public struct RunEnvironment: Equatable, Sendable {
    public var variables: [String: String]
    /// How the shell that supplied the variables was started, such as `/bin/zsh -l -i`.
    public var shellMode: String

    /// The shell's variables without the ones that describe the shell itself, a `LANG` when none of the locale
    /// variables is set, and the job's `env` on top.
    init(shell: [String: String], shellMode: String, job: [String: String]) {
        var variables = shell.filter { !["PWD", "OLDPWD", "SHLVL", "_"].contains($0.key) }
        if ["LC_ALL", "LC_CTYPE", "LANG"].allSatisfy({ variables[$0] == nil }) { variables["LANG"] = "en_US.UTF-8" }
        self.variables = variables.merging(job) { _, job in job }
        self.shellMode = shellMode
    }

    public func executable(named name: String) -> String? {
        lookUp(name, onPath: variables["PATH"])
    }
}

/// Looks in each folder of `path` and never asks a shell, which may know the name as an alias.
func lookUp(_ name: String, onPath path: String?) -> String? {
    for folder in (path ?? "").split(separator: ":") where folder.hasPrefix("/") {
        let file = "\(folder)/\(name)"
        var info = stat()
        if stat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(file, X_OK) == 0 { return file }
    }
    return nil
}

/// Starts the user's shell as a login shell and reads the environment it ends up with.
struct LoginShell {
    var account: UserAccount
    var caller: [String: String]
    var timeLimit: Duration

    /// The variables the shell starts from. Only `SSH_AUTH_SOCK` comes from the caller.
    var base: [String: String] {
        var base = [
            "HOME": account.home, "USER": account.name, "LOGNAME": account.name, "SHELL": account.shell,
            "TMPDIR": userTemporaryFolder(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        base["SSH_AUTH_SOCK"] = caller["SSH_AUTH_SOCK"]
        return base
    }

    /// Tries an interactive login shell first, because startup files that only an interactive shell reads
    /// often set `PATH`. Then tries a login shell that is not interactive. `interactiveProblem` says what went
    /// wrong with the interactive shell when the other one gave the environment.
    func capture(with supervisor: Supervisor) -> Result<(variables: [String: String], mode: String, interactiveProblem: String?), ShellProblem> {
        var problems: [String] = []
        for flags in [["-l", "-i"], ["-l"]] where !supervisor.checkSignals() {
            let mode = shellCommand([account.shell] + flags)
            switch read(flags, supervisor) {
            case .success(let variables): return .success((variables, mode, problems.first))
            case .failure(let problem): problems.append("\(mode) \(problem.description)")
            }
        }
        return .failure(ShellProblem(problems.joined(separator: "; ")))
    }

    private func read(_ flags: [String], _ supervisor: Supervisor) -> Result<[String: String], ShellProblem> {
        let start = "jugi-\(UUID().uuidString)-start"
        let end = "jugi-\(UUID().uuidString)-end"
        // Absolute paths, because startup files can define functions and aliases with these names.
        let script = "/usr/bin/printf '%s\\0' \(start); /usr/bin/env -0; /usr/bin/printf '%s\\0' \(end)"
        let command = ChildCommand(
            executable: account.shell, arguments: flags + ["-c", script], environment: base,
            workingFolder: account.home, output: .capture
        )
        let result: ChildResult
        do {
            result = try supervisor.run(command, limit: timeLimit)
        } catch {
            return .failure(ShellProblem("could not start: \(error)"))
        }
        switch result.stoppedBy {
        case .timeLimit?: return .failure(ShellProblem("did not finish within \(timeLimit.inSeconds)"))
        case .interrupt?: return .failure(ShellProblem("was interrupted"))
        case nil: break
        }
        guard let variables = Self.parse(result.output, start: start, end: end) else {
            let ending = switch result.status {
            // jugi closes the pipe once it has read all it keeps, so the next write ends the shell, or its last
            // command, with SIGPIPE.
            case .signal(SIGPIPE), .code(128 + SIGPIPE): "printed more than jugi reads before the end of its environment"
            case .code(let code): "exited with code \(code) without printing its environment"
            case .signal(let signal): "was stopped by signal \(signal) without printing its environment"
            }
            return .failure(ShellProblem(ending))
        }
        return .success(variables)
    }

    /// Reads only what is between the markers. Startup files may print anything before or after them.
    static func parse(_ output: Data, start: String, end: String) -> [String: String]? {
        guard let from = output.range(of: Data((start + "\0").utf8)),
              let to = output.range(of: Data((end + "\0").utf8), in: from.upperBound..<output.endIndex)
        else { return nil }
        var variables: [String: String] = [:]
        for entry in output[from.upperBound..<to.lowerBound].split(separator: 0) {
            guard let equals = entry.firstIndex(of: UInt8(ascii: "=")), equals > entry.startIndex else { continue }
            variables[String(decoding: entry[..<equals], as: UTF8.self)] = String(decoding: entry[(equals + 1)...], as: UTF8.self)
        }
        return variables
    }
}

struct ShellProblem: Error, Equatable, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

extension Duration {
    /// Such as "20 seconds" or "0.5 seconds", for messages.
    var inSeconds: String {
        let (seconds, attoseconds) = components
        let tenths = attoseconds / 100_000_000_000_000_000
        let number = tenths == 0 ? "\(seconds)" : "\(seconds).\(tenths)"
        return number == "1" ? "1 second" : "\(number) seconds"
    }
}

/// The per-user temporary folder that launchd gives processes, whatever the caller's `TMPDIR` says.
private func userTemporaryFolder() -> String {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return "/tmp/" }
    return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
}
