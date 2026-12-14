import Foundation

/// What Codex's sandbox lets a job do, as far as the job's own settings say. Codex's configuration file can allow
/// more, so the agent goes by what Codex tells it in each turn, and jugi's text names only what the job lacks.
struct CodexSandbox {
    static let fullAccess = "danger-full-access"
    static let workspaceWrite = "workspace-write"

    /// The job's extra arguments.
    let arguments: [String]
    /// nil when the job leaves the mode to Codex's configuration.
    private(set) var mode: String?
    /// Where the extra arguments set `mode`, or nil when `--permission` sets it or nothing.
    private var modeArgument: ValueAt?
    private(set) var network = false
    /// The folders that `--add-dir` and `sandbox_workspace_write.writable_roots` make writable.
    private(set) var folders: [String] = []
    /// Why Codex refuses the job's options, or nil.
    private(set) var refusal: String?
    /// Whether `--` ends Codex's options in the extra arguments. Codex takes the word after it as the prompt, and
    /// refuses an option there.
    private var endsOptions = false

    /// Reads the options of `codex exec` that set the sandbox: `-s`, `--approve-for-me`, the bypass flag, `--add-dir`,
    /// and `-c` with `sandbox_mode` or `sandbox_workspace_write`, in each spelling that Codex takes.
    init(_ settings: JobSettings) {
        arguments = settings.extraArgs
        // jugi edit and jugi add ask before the store turns an empty --permission into none.
        var choices = settings.permission.trimmedNonEmpty.map { [ModeChoice(kind: .permission, words: "--permission \($0)", mode: $0, at: nil)] } ?? []
        var overrides = CodexOverrides()
        var modeOverride: ValueAt?
        var index = 0
        while index < arguments.count {
            guard arguments[index] != "--" else {
                endsOptions = true
                break
            }
            let option = CodexOption(arguments, at: index)
            index = option.next
            switch option.name {
            case "-s", "--sandbox":
                guard let value = option.value else { continue }
                choices.append(ModeChoice(kind: .sandbox, words: option.words, mode: value.text, at: value.at))
            case "--approve-for-me", "--not-so-yolo":
                choices.append(ModeChoice(kind: .approveForMe, words: option.words, mode: Self.workspaceWrite, at: nil))
            case "--dangerously-bypass-approvals-and-sandbox", "--yolo":
                choices.append(ModeChoice(kind: .bypass, words: option.words, mode: Self.fullAccess, at: nil))
            case "--add-dir":
                option.value.map { folders.append($0.text) }
            case "-c", "--config":
                guard let value = option.value, overrides.apply(value.text) == "sandbox_mode" else { continue }
                modeOverride = ValueAt(start: value.at.start, index: value.at.index, prefix: value.at.prefix + "sandbox_mode=")
            default:
                continue
            }
        }
        if case .table(let workspace)? = overrides.root["sandbox_workspace_write"] {
            network = workspace["network_access"] == .bool(true)
            if case .array(let roots)? = workspace["writable_roots"] {
                folders += roots.compactMap { if case .string(let root) = $0 { root } else { nil } }
            }
        }
        refusal = ModeChoice.refusal(choices)
        // The bypass flag beats a sandbox option, which Codex takes with neither --approve-for-me nor another one, and
        // each beats the configuration.
        if let decides = choices.first(where: { $0.kind == .bypass }) ?? choices.last {
            (mode, modeArgument) = (decides.mode, decides.at)
        } else if case .string(let configured)? = overrides.root["sandbox_mode"] {
            (mode, modeArgument) = (configured, modeOverride)
        }
    }

    /// What the agent is told about the sandbox, or nil for a job that jugi starts without one.
    var instruction: String? {
        mode == Self.fullAccess ? nil : codexSandboxInstruction
    }

    /// What to change so that the sandbox allows what it denied. It names only settings that the job lacks, and none
    /// that would allow less than the job has. A step that changes the mode changes it where the job sets it, because
    /// Codex refuses a mode that is set twice.
    func fix(for job: JobID, cwd: String) -> String {
        let edit = "jugi edit \(job)"
        guard mode != Self.fullAccess else {
            return "The job runs without Codex's sandbox (\(Self.fullAccess)), so the sandbox did not deny this. See what failed with jugi logs \(job)."
        }
        var has: [String] = []
        var steps: [String] = []
        let why = "Codex allows writes and the network only in \(Self.workspaceWrite)"
        if mode == Self.workspaceWrite {
            has.append(Self.workspaceWrite)
        } else if let at = modeArgument {
            var changed = arguments
            changed[at.index] = at.prefix + Self.workspaceWrite
            if let options = replacingExtraArgs(changed) {
                steps.append("\(why), and the job sets the sandbox mode in its extra arguments, so first run \(edit) \(options).")
            } else {
                let old = arguments[at.start...at.index].joined(separator: " ")
                let new = changed[at.start...at.index].joined(separator: " ")
                steps.append("\(why), and the job sets the sandbox mode with \(old) in its extra arguments, so first change that to \(new), giving every argument again with \(edit) --extra-arg. \(notPrinted("an argument"))")
            }
        } else {
            steps.append("\(why), so first run \(edit) --permission \(Self.workspaceWrite).")
        }
        // jugi edit --add-extra-arg adds at the end, so after a `--` the steps that add an option say it in words.
        if endsOptions {
            steps.append("Codex reads no option after the -- in the job's extra arguments, and jugi edit --add-extra-arg adds at the end, so to add an option, give every argument again with \(edit) --extra-arg.")
        }
        if network {
            has.append(mode == Self.workspaceWrite ? "the network" : "the network setting")
        } else if endsOptions {
            steps.append("For the network, add -c sandbox_workspace_write.network_access=true before the --.")
        } else {
            steps.append("For the network, run \(edit) --add-extra-arg=-c --add-extra-arg=sandbox_workspace_write.network_access=true.")
        }
        // Codex keeps the .git folder of a writable folder read-only, so a job that commits needs it as a folder of its
        // own. A working folder without a .git folder is not a repository, or is a worktree whose commits go elsewhere.
        let git = (cwd as NSString).appendingPathComponent(".git")
        if let real = realFolder(git) {
            let named = sandboxFolder(git, in: cwd) == nil ? real : git
            if folders.contains(where: { sandboxFolder($0, in: cwd) == real }) {
                has.append(named)
            } else if endsOptions {
                steps.append("To commit in its working folder, add --add-dir \(shellWord(named) ?? "and its .git folder") before the --.")
            } else if let options = addingExtraArgs(["--add-dir", named]) {
                steps.append("To commit in its working folder, run \(edit) \(options).")
            } else {
                steps.append("To commit in its working folder, add --add-dir and its .git folder to the job's extra arguments with \(edit) --add-extra-arg. \(notPrinted("the folder's path"))")
            }
        }
        steps.append(endsOptions
            ? "To write in another folder, add --add-dir and the folder before the --."
            : "To write in another folder, run \(edit) --add-extra-arg=--add-dir --add-extra-arg=<folder>.")
        return ((has.isEmpty ? [] : ["The job already has \(listed(has))."]) + steps).joined(separator: " ")
    }
}

/// The path of folder `path` with every link in it resolved, or nil when there is no such folder.
private func realFolder(_ path: String) -> String? {
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue,
          let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// The real path of the folder that Codex's sandbox makes writable for `path`, or nil when it makes none. Codex takes a
/// relative path in its working folder and works out `.` and `..` from the text. It follows a link at the top of a
/// path, such as /var on a Mac, and refuses a path that goes through one further down.
private func sandboxFolder(_ path: String, in cwd: String) -> String? {
    guard let base = path.hasPrefix("/") ? "" : realFolder(cwd) else { return nil }
    var parts: [Substring] = []
    for part in (base + "/" + path).split(separator: "/") where part != "." {
        if part == ".." { _ = parts.popLast() } else { parts.append(part) }
    }
    for depth in parts.indices.dropFirst() {
        let ancestor = "/" + parts[...depth].joined(separator: "/")
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: ancestor)) != nil { return nil }
    }
    return realFolder("/" + parts.joined(separator: "/"))
}

/// One setting of the job that chooses Codex's sandbox mode: `--permission`, or an option in the extra arguments.
private struct ModeChoice {
    enum Kind { case permission, sandbox, approveForMe, bypass }

    let kind: Kind
    /// The setting as the job gives it, such as `-s read-only`.
    let words: String
    let mode: String
    /// Where an extra argument holds the mode. nil for `--permission` and a flag.
    let at: ValueAt?

    /// jugi passes `--permission` as `-s`, and Codex takes one `-s`. It takes `--approve-for-me` with neither `-s` nor
    /// the bypass flag, and no flag twice. It takes the bypass flag with `-s`, and the flag wins.
    func conflicts(with other: ModeChoice) -> Bool {
        let kinds: Set = [kind, other.kind]
        return kind == other.kind || kinds.contains(.approveForMe) || kinds == [.permission, .sandbox]
    }

    static func refusal(_ choices: [ModeChoice]) -> String? {
        for (offset, first) in choices.enumerated() {
            guard let second = choices.dropFirst(offset + 1).first(where: first.conflicts) else { continue }
            let twice = "The job would set Codex's sandbox twice, with \(first.words) and with \(second.words) in its extra arguments, and Codex refuses to start like that."
            guard first.kind == .permission else { return twice + " Keep one of them and leave the other out of the extra arguments." }
            return twice + " Keep --permission and leave \(second.words) out of the extra arguments, or clear --permission with --permission '' and keep \(second.words)."
        }
        return nil
    }
}

/// Where the extra arguments hold the value of an option: the option starts at index `start`, and the value is the
/// text after `prefix` in the argument at `index`.
private struct ValueAt {
    let start: Int
    let index: Int
    let prefix: String
}

/// An option of `codex exec` at an index of a job's extra arguments, read as Codex's parser reads it: a value after
/// `=` in a long option, attached to a short one with or without `=`, or in the next argument.
private struct CodexOption {
    let name: String
    /// The text of the option's value, and where it is.
    let value: (text: String, at: ValueAt)?
    /// The option as the job gives it, such as `-s read-only` or `--sandbox=read-only`.
    let words: String
    /// The index of the argument after the option.
    let next: Int

    private static let takesValue: Set = ["-s", "--sandbox", "--add-dir", "-c", "--config"]

    init(_ arguments: [String], at index: Int) {
        let argument = arguments[index]
        var name = argument
        var attached: (text: String, prefix: String)?
        if argument.hasPrefix("--"), let equals = argument.firstIndex(of: "=") {
            name = String(argument[..<equals])
            attached = (String(argument[argument.index(after: equals)...]), name + "=")
        } else if !argument.hasPrefix("--"), argument.hasPrefix("-"), argument.count > 2, Self.takesValue.contains(String(argument.prefix(2))) {
            name = String(argument.prefix(2))
            let rest = argument.dropFirst(2)
            attached = rest.hasPrefix("=") ? (String(rest.dropFirst()), name + "=") : (String(rest), name)
        }
        self.name = name
        if let attached {
            value = (attached.text, ValueAt(start: index, index: index, prefix: attached.prefix))
            words = argument
            next = index + 1
        } else if Self.takesValue.contains(name), index + 1 < arguments.count, arguments[index + 1] != "--" {
            value = (arguments[index + 1], ValueAt(start: index, index: index + 1, prefix: ""))
            words = "\(argument) \(arguments[index + 1])"
            next = index + 2
        } else {
            value = nil
            words = argument
            next = index + 1
        }
    }
}

/// A command that the sandbox denies fails with an ordinary error, so the agent has to be told how to tell one from
/// another failure. It goes by the permissions instructions that Codex sends in every turn.
let codexSandboxInstruction = """
    Codex runs your shell commands in a sandbox, and its permissions instructions say what the sandbox restricts: the `sandbox_mode`, whether network access is restricted or enabled, and which folders are writable or read-only. A command that fails because it needs something that those instructions say is restricted is a sandbox denial, whatever its error says. While network access is restricted, a network command fails with an ordinary error, such as a host name that cannot be resolved, and that is a sandbox denial; while network access is enabled, the same error is not. Report a sandbox denial with blocked_reason "permission" and blocked_on "\(codexSandboxName)", and say in the summary what the sandbox denied. Any other failure is not a sandbox denial.
    """

/// The `on` of a block that Codex's sandbox caused.
let codexSandboxName = "Codex sandbox"

/// "a", "a and b", or "a, b, and c".
func listed(_ items: [String]) -> String {
    switch items.count {
    case 0, 1: items.joined()
    case 2: "\(items[0]) and \(items[1])"
    default: items.dropLast().joined(separator: ", ") + ", and " + items[items.count - 1]
    }
}
