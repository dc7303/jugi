import Foundation
@testable import JugiCore
import Testing

private let codex = try! #require(Agent.codex.adapter)
private let claude = try! #require(Agent.claude.adapter)
private let jobID = try! JobID("nightly-sync")
private let folder = URL(fileURLWithPath: "/runs/nightly-sync/20261208T100000Z-s", isDirectory: true)

/// A working folder that holds a .git folder, as a repository does, and one that does not.
private let site = workingFolder("site", git: true)
private let notes = workingFolder("notes", git: false)

/// A folder in the temporary folder, which is on /var on a Mac. /var is a link to /private/var.
private func workingFolder(_ name: String, git: Bool) -> String {
    let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("jugi-sandbox-tests/\(name)")
    try! FileManager.default.createDirectory(atPath: path + (git ? "/.git" : ""), withIntermediateDirectories: true)
    return path
}

/// A link to `site` beside it, so below the top of its path.
private let linkToSite: String = {
    let link = (NSTemporaryDirectory() as NSString).appendingPathComponent("jugi-sandbox-tests/link-to-site")
    if (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == nil {
        try! FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: site)
    }
    return link
}()

/// The path with every link in it resolved.
private func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}

private func settings(_ permission: String?, _ extraArgs: [String] = [], cwd: String = site) -> JobSettings {
    var settings = JobSettings(name: "Nightly sync", schedule: .hourly, cwd: cwd)
    settings.agent = .codex
    settings.permission = permission
    settings.extraArgs = extraArgs
    return settings
}

private func stdin(_ settings: JobSettings) -> String {
    String(decoding: codex.invocation(for: settings, prompt: "Sync the site.", runFolder: folder).stdin, as: UTF8.self)
}

/// The block that a run gets when the agent reports `summary` on `on`, with Codex's own sandbox name by default.
private func block(_ settings: JobSettings, on: String = "Codex sandbox", summary: String = "The sandbox denied it.") -> Outcome {
    let report = ["outcome": "blocked", "blocked_reason": "permission", "blocked_on": on, "summary": summary]
    let text = String(decoding: try! JSONSerialization.data(withJSONObject: report, options: .sortedKeys), as: UTF8.self)
    let message = ["type": "item.completed", "item": ["type": "agent_message", "text": text]] as [String: Any]
    let events = Data((String(decoding: try! JSONSerialization.data(withJSONObject: message), as: UTF8.self) + "\n").utf8)
    return codex.read(status: .code(0), events: events, stderr: Data(), job: jobID, settings: settings).outcome
}

private let firstWorkspaceWrite = "Codex allows writes and the network only in workspace-write, so first run jugi edit nightly-sync --permission workspace-write."
private func firstInExtraArgs(_ options: String) -> String {
    "Codex allows writes and the network only in workspace-write, and the job sets the sandbox mode in its extra arguments, so first run jugi edit nightly-sync \(options)."
}
private let network = "For the network, run jugi edit nightly-sync --add-extra-arg=-c --add-extra-arg=sandbox_workspace_write.network_access=true."
private let commit = "To commit in its working folder, run jugi edit nightly-sync --add-extra-arg=--add-dir --add-extra-arg=\(site)/.git."
private let otherFolder = "To write in another folder, run jugi edit nightly-sync --add-extra-arg=--add-dir --add-extra-arg=<folder>."
private let withoutSandbox = "The job runs without Codex's sandbox (danger-full-access), so the sandbox did not deny this. See what failed with jugi logs nightly-sync."
private let openNetwork = ["-c", "sandbox_workspace_write.network_access=true"]

/// `depth` arrays and inline tables inside one another around the value 1, of `kinds` in turn from the outside.
private func nested(_ depth: Int, _ kinds: [(open: String, close: String)]) -> String {
    let levels = (0..<depth).map { kinds[$0 % kinds.count] }
    return levels.map(\.open).joined() + "1" + levels.reversed().map(\.close).joined()
}

struct CodexSandboxTests {
    /// Codex tells the model in every turn what its sandbox restricts, so the paragraph names a failure that looks
    /// like a denied network only for the turn in which Codex says that the network is restricted.
    @Test func theParagraphGoesByWhatCodexSaysTheSandboxRestricts() {
        let text = stdin(settings("workspace-write", openNetwork))
        #expect(text.hasPrefix(Report.instruction + "\n\n" + codexSandboxInstruction + "\n\nTask:\n"))
        for words in [
            "its permissions instructions say what the sandbox restricts: the `sandbox_mode`, whether network access is restricted or enabled, and which folders are writable or read-only.",
            "A command that fails because it needs something that those instructions say is restricted is a sandbox denial, whatever its error says.",
            "While network access is restricted, a network command fails with an ordinary error, such as a host name that cannot be resolved, and that is a sandbox denial; while network access is enabled, the same error is not.",
            #"Report a sandbox denial with blocked_reason "permission" and blocked_on "Codex sandbox""#,
            "Any other failure is not a sandbox denial.",
        ] {
            #expect(text.contains(words), "\(words)")
        }
    }

    @Test(arguments: [
        ("danger-full-access as the permission", settings("danger-full-access")),
        ("danger-full-access in the extra arguments", settings(nil, ["-s", "danger-full-access"])),
        ("danger-full-access as --sandbox=", settings(nil, ["--sandbox=danger-full-access"])),
        ("the bypass flag", settings("workspace-write", ["--dangerously-bypass-approvals-and-sandbox"])),
        ("danger-full-access in Codex's configuration", settings(nil, ["-c", #"sandbox_mode="danger-full-access""#])),
    ])
    func aJobThatJugiStartsWithoutASandboxIsNotToldAboutOne(_ rule: String, settings: JobSettings) {
        #expect(stdin(settings) == Report.instruction + "\n\nTask:\nSync the site.", "\(rule)")
    }

    @Test(arguments: [nil, "read-only", "workspace-write"] as [String?])
    func aJobWithASandboxIsToldAboutIt(permission: String?) {
        #expect(stdin(settings(permission)).contains(codexSandboxInstruction))
    }

    /// Each combination of mode and network, and what the text says for it. The text never names a setting that the
    /// job has, and never one that allows less than the job has.
    @Test(arguments: [
        ("no mode, so Codex's own", settings(nil), [firstWorkspaceWrite, network, commit, otherFolder]),
        ("read-only", settings("read-only"), [firstWorkspaceWrite, network, commit, otherFolder]),
        ("read-only with the network setting", settings("read-only", openNetwork), ["The job already has the network setting.", firstWorkspaceWrite, commit, otherFolder]),
        ("workspace-write", settings("workspace-write"), ["The job already has workspace-write.", network, commit, otherFolder]),
        ("workspace-write with the network closed on purpose", settings("workspace-write", ["-c", "sandbox_workspace_write.network_access=false"]),
         ["The job already has workspace-write.", network, commit, otherFolder]),
        ("workspace-write and the network", settings("workspace-write", openNetwork), ["The job already has workspace-write and the network.", commit, otherFolder]),
        ("both through Codex's configuration", settings(nil, ["--config", #"sandbox_mode="workspace-write""#, "--config=sandbox_workspace_write.network_access=true"]),
         ["The job already has workspace-write and the network.", commit, otherFolder]),
        ("an option beats the configuration", settings(nil, ["-c", "sandbox_mode=danger-full-access", "--sandbox", "workspace-write"]),
         ["The job already has workspace-write.", network, commit, otherFolder]),
        ("everything, with the .git folder as an absolute path", settings("workspace-write", openNetwork + ["--add-dir", "\(site)/.git"]),
         ["The job already has workspace-write, the network, and \(site)/.git.", otherFolder]),
        ("the .git folder as a relative path", settings("workspace-write", ["--add-dir=.git"]), ["The job already has workspace-write and \(site)/.git.", network, otherFolder]),
        ("danger-full-access", settings("danger-full-access"), [withoutSandbox]),
        ("the bypass flag, which beats a mode", settings("read-only", ["--dangerously-bypass-approvals-and-sandbox"]), [withoutSandbox]),
        ("the bypass flag before a sandbox option, which it beats too", settings(nil, ["--yolo", "-s", "workspace-write"]), [withoutSandbox]),
    ] as [(String, JobSettings, [String])])
    func theTextNamesOnlyWhatTheJobLacks(_ rule: String, settings: JobSettings, text: [String]) {
        let summary = "The sandbox denied it."
        #expect(block(settings) == .blocked(Block(reason: .permission, on: "Codex sandbox", detail: summary, fix: text.joined(separator: " "))), "\(rule)")
    }

    /// Only a working folder that holds a .git folder gets the step for commits, so a job that does not work in a
    /// repository is not told to add a folder that does not exist. A worktree that git made beside its repository
    /// holds a .git file, and its commits go to the repository's .git folder, so it gets no such step either.
    @Test func theCommitStepIsNamedOnlyForAWorkingFolderThatHoldsAGitFolder() {
        let worktree = workingFolder("worktree", git: false)
        FileManager.default.createFile(atPath: worktree + "/.git", contents: Data("gitdir: /elsewhere/.git/worktrees/site\n".utf8))
        for cwd in [notes, worktree] {
            let text = ["The job already has workspace-write.", network, otherFolder].joined(separator: " ")
            #expect(block(settings("workspace-write", cwd: cwd)) == .blocked(Block(reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.", fix: text)), "\(cwd)")
        }
    }

    /// A folder of the job is its .git folder when Codex's sandbox makes that folder writable with it, as codex sandbox
    /// of codex-cli 0.174.0 showed: Codex works out `.`, `..`, and slashes from the text, and follows a link at the top
    /// of a path, so /private/var and /var lead to the same folder. It refuses a path through a link further down, but
    /// not one that `..` leaves again.
    @Test(arguments: [
        ("/private/var for /var", site, "\(realPath(site))/.git", true),
        ("/var for /private/var", realPath(site), "\(site)/.git", true),
        ("a slash at the end", site, "\(site)/.git/", true),
        ("two slashes", site, "\(site)//.git", true),
        ("..", site, "\(site)/../site/.git", true),
        (".", site, "\(site)/.git/.", true),
        ("a link below the top", site, "\(linkToSite)/.git", false),
        ("a link that .. leaves", site, "\(linkToSite)/../site/.git", true),
    ])
    func aFolderIsTheGitFolderWhenCodexMakesThatFolderWritableWithIt(_ rule: String, cwd: String, folder: String, counts: Bool) {
        let commit = "To commit in its working folder, run jugi edit nightly-sync --add-extra-arg=--add-dir --add-extra-arg=\(cwd)/.git."
        let text = counts ? ["The job already has workspace-write and \(cwd)/.git.", network, otherFolder] : ["The job already has workspace-write.", network, commit, otherFolder]
        guard case .blocked(let block) = block(settings("workspace-write", ["--add-dir", folder], cwd: cwd)) else { Issue.record("not blocked"); return }
        #expect(block.fix == text.joined(separator: " "), "\(rule)")
    }

    /// Codex refuses a writable folder whose path goes through a link below its top, so the step for commits names the
    /// .git folder of a working folder that such a link leads to by its real path.
    @Test func theCommitStepNamesTheGitFolderByARealPathWhenALinkLeadsToIt() {
        let commit = "To commit in its working folder, run jugi edit nightly-sync --add-extra-arg=--add-dir --add-extra-arg=\(realPath(site))/.git."
        #expect(block(settings("workspace-write", cwd: linkToSite)) == .blocked(Block(
            reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.",
            fix: ["The job already has workspace-write.", network, commit, otherFolder].joined(separator: " ")
        )))
        #expect(block(settings("workspace-write", ["--add-dir", "\(realPath(site))/.git"], cwd: linkToSite)) == .blocked(Block(
            reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.",
            fix: ["The job already has workspace-write and \(realPath(site))/.git.", network, otherFolder].joined(separator: " ")
        )))
    }

    /// The spellings of the network setting, and whether Codex has the network with each, as `codex sandbox` of
    /// codex-cli 0.174.0 showed: Codex reads the value as TOML, a later setting wins, an inline table replaces the whole
    /// table, and a key with spaces around its dot or with quotes is another key. A dotted key in an inline table adds
    /// to a table that another dotted key made, but not to an inline table, which makes the whole value text to Codex.
    /// A comment or a line break ends a value, and an inline table may hold line breaks and comments between its parts
    /// and a comma after its last pair, as `codex exec` showed, but no line break in a dotted key and no comment over its
    /// `}`.
    @Test(arguments: [
        (["sandbox_workspace_write.network_access=true # open it"], true),
        (["sandbox_workspace_write.network_access=true#x"], true),
        (["sandbox_workspace_write={network_access=true} # c"], true),
        (["sandbox_workspace_write.network_access=true\n# open it\n"], true),
        (["sandbox_workspace_write={ network_access = true, }"], true),
        (["sandbox_workspace_write={\n network_access = true\n}"], true),
        (["sandbox_workspace_write={ # c\n network_access = true }"], true),
        (["sandbox_workspace_write={ network_access\n = true }"], true),
        (["sandbox_workspace_write={ network_access = true # c }"], false),
        (["sandbox_workspace_write={ network_access = true,, }"], false),
        (["sandbox_workspace_write={ x\n.y = 1, network_access = true }"], false),
        (["sandbox_workspace_write={network_access=true, x.a=1, x.b=2}"], true),
        (["sandbox_workspace_write={network_access=true, x={a=1}, x.b=2}"], false),
        (["sandbox_workspace_write={network_access=true, x.a={b=1}, x.a.c=2}"], false),
        (["sandbox_workspace_write.network_access=true"], true),
        (["sandbox_workspace_write.network_access = true"], true),
        ([" sandbox_workspace_write.network_access=true "], true),
        (["sandbox_workspace_write={network_access=true}"], true),
        (["sandbox_workspace_write = { network_access = true }"], true),
        (["sandbox_workspace_write={network_access=true, writable_roots=[]}"], true),
        (["sandbox_workspace_write.network_access=false"], false),
        ([#"sandbox_workspace_write.network_access="true""#], false),
        (["sandbox_workspace_write.network_access=True"], false),
        (["sandbox_workspace_write . network_access=true"], false),
        ([#""sandbox_workspace_write".network_access=true"#], false),
        (["sandbox_workspace_write.network_access=true", #"sandbox_workspace_write={writable_roots=["/data/out"]}"#], false),
        ([#"sandbox_workspace_write={writable_roots=["/data/out"]}"#, "sandbox_workspace_write.network_access=true"], true),
        (["sandbox_workspace_write={network_access=true}", "sandbox_workspace_write.network_access=false"], false),
        (["sandbox_workspace_write.network_access=false", "sandbox_workspace_write={network_access=true}"], true),
    ])
    func theNetworkSettingIsReadAsCodexReadsIt(_ configs: [String], open: Bool) {
        let job = settings("workspace-write", configs.flatMap { ["-c", $0] })
        let text = open ? ["The job already has workspace-write and the network.", commit, otherFolder] : ["The job already has workspace-write.", network, commit, otherFolder]
        #expect(block(job) == .blocked(Block(reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.", fix: text.joined(separator: " "))), "\(configs)")
    }

    /// The spellings of a writable folder, and whether the job's .git folder is one with each, as `codex sandbox`
    /// showed: `writable_roots` is an array of strings, and a relative folder is in the working folder.
    @Test(arguments: [
        (["-c", #"sandbox_workspace_write.writable_roots=["\#(site)/.git"]"#], true),
        (["-c", "sandbox_workspace_write.writable_roots=['\(site)/.git']"], true),
        (["-c", #"sandbox_workspace_write.writable_roots = [ "\#(site)/.git" , ]"#], true),
        (["-c", #"sandbox_workspace_write={writable_roots=["\#(site)/.git"]}"#], true),
        (["--config", #"sandbox_workspace_write={ writable_roots = [ ".git" ] }"#], true),
        (["-c", #"sandbox_workspace_write.writable_roots=["\#(site)/.git/"]"#], true),
        (["-c", #"sandbox_workspace_write.writable_roots=["../site/.git"]"#], true),
        (["-c", #"sandbox_workspace_write.writable_roots=["../notes/../site/./.git"]"#], true),
        (["-c", #"sandbox_workspace_write.writable_roots=["/data/out", "\#(site)/.git"]"#], true),
        (["-c", #"sandbox_workspace_write.writable_roots="\#(site)/.git""#], false),
        (["-c", #"sandbox_workspace_write.writable_roots=["\#(site)/.git"]"#, "-c", "sandbox_workspace_write={network_access=false}"], false),
        (["--add-dir", "/data/in", "-c", #"sandbox_workspace_write.writable_roots=["/data/out"]"#], false),
        (["--add-dir=.git", "-c", "sandbox_workspace_write.writable_roots=[]"], true),
        (["-c", #"sandbox_workspace_write.writable_roots=["\#(site)/.git"] # c"#], true),
        (["-c", "sandbox_workspace_write.writable_roots=[ \".git\", # the git folder\n ]"], true),
        (["-c", "sandbox_workspace_write.writable_roots=[\"\"\"\(site)/.git\"\"\"]"], true),
        (["-c", "sandbox_workspace_write.writable_roots=[\"\"\"\n\(site)/.git\"\"\"]"], true),
        (["-c", "sandbox_workspace_write.writable_roots=['''\(site)/.git''']"], true),
    ] as [([String], Bool)])
    func theWritableFoldersAreReadAsCodexReadsThem(_ arguments: [String], hasGit: Bool) {
        let text = hasGit ? ["The job already has workspace-write and \(site)/.git.", network, otherFolder] : ["The job already has workspace-write.", network, commit, otherFolder]
        #expect(block(settings("workspace-write", arguments)) == .blocked(Block(reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.", fix: text.joined(separator: " "))), "\(arguments)")
    }

    /// Codex reads a `-c` value of at most 80 arrays and inline tables inside one another, whose dotted keys have at
    /// most 80 parts, and takes a deeper one as its text, as `codex exec` of codex-cli 0.174.0 showed. jugi reads it the
    /// same way, so a value too deep to read says nothing about the sandbox, and no depth stops jugi add, jugi edit, or
    /// jugi run, which read it, also for a job that jugi stored before it read such values.
    @Test(arguments: [(80, true), (81, false), (30_000, false)])
    func aValueNestedDeeperThanCodexReadsIsText(depth: Int, read: Bool) {
        let key = Array(repeating: "a", count: depth).joined(separator: ".")
        let values = [[("[", "]")], [("{a=", "}")], [("{a=", "}"), ("[", "]")]].map { "x=" + nested(depth - 1, $0) } + ["x={\(key)=1}"]
        let has = read ? ["The job already has workspace-write and the network."] : ["The job already has workspace-write.", network]
        for value in values {
            let job = settings("workspace-write", ["-c", "sandbox_workspace_write={network_access=true, \(value)}"])
            #expect(block(job) == .blocked(Block(
                reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.", fix: (has + [commit, otherFolder]).joined(separator: " ")
            )), "\(depth): \(value.prefix(12))")
            #expect(codex.refusal(for: job) == nil && stdin(job).contains(codexSandboxInstruction), "\(depth): \(value.prefix(12))")
        }
    }

    /// The deepest value that Codex reads: 80 inline tables inside one another, the inner ones each with a key of 80
    /// parts. And a `-c` key of any length, which Codex splits at its dots itself.
    @Test func theDeepestValueThatCodexReadsStopsNothing() {
        let key = Array(repeating: "a", count: 80).joined(separator: ".")
        let deepest = String(repeating: "{\(key)=", count: 79) + "1" + String(repeating: "}", count: 79)
        let job = settings("workspace-write", ["-c", "sandbox_workspace_write={network_access=true, x=\(deepest)}"])
        #expect(block(job) == .blocked(Block(
            reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.",
            fix: ["The job already has workspace-write and the network.", commit, otherFolder].joined(separator: " ")
        )))
        let long = "sandbox_workspace_write.network_access." + Array(repeating: "a", count: 30_000).joined(separator: ".") + "=true"
        for arguments in [["-c", long], openNetwork + ["-c", long]] {
            let job = settings("workspace-write", arguments)
            #expect(block(job) == .blocked(Block(
                reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.",
                fix: ["The job already has workspace-write.", network, commit, otherFolder].joined(separator: " ")
            )))
            #expect(codex.refusal(for: job) == nil && stdin(job).contains(codexSandboxInstruction))
        }
    }

    /// A mode in Codex's configuration is TOML too, with its escapes, or the text without the quotes at its ends when it
    /// is not, as `codex sandbox` of codex-cli 0.174.0 showed for `'workspace-write` and `workspace\u002Dwrite`. A comment
    /// ends the value. A string in three quotes may hold line breaks: one right after its opening quotes is left out, and
    /// so is a `\` at the end of a line with the space and line breaks after it, as `codex exec` showed.
    @Test(arguments: [
        (#"sandbox_mode="workspace-write" # c"#, true), ("sandbox_mode=\"\"\"workspace-write\"\"\"", true),
        ("sandbox_mode=\"\"\"workspace-write\"\"\"\"", false), ("sandbox_mode=\"\"\"workspace-\\\n   write\"\"\"", true),
        ("sandbox_mode=\"\"\"\nworkspace-write\"\"\"", true), ("sandbox_mode='''\nworkspace-write'''", true),
        ("sandbox_mode='''workspace-write''''", false), (#"sandbox_mode="workspace\u+02dwrite""#, false),
        ("sandbox_mode='workspace-write'", true), ("sandbox_mode = workspace-write", true), (#"sandbox_mode="workspace-write""#, true),
        (#"sandbox_mode=" workspace-write""#, false), ("sandbox_mode=read-only", false),
        ("sandbox_mode='workspace-write", true), (#"sandbox_mode=workspace-write""#, true), ("sandbox_mode='read-only", false),
        (#"sandbox_mode="workspace\u002Dwrite""#, true), (#"sandbox_mode="workspace\U0000002Dwrite""#, true),
    ])
    func theModeInTheConfigurationIsReadAsCodexReadsIt(_ config: String, workspaceWrite: Bool) {
        guard case .blocked(let block) = block(settings(nil, ["-c", config])) else { Issue.record("not blocked"); return }
        #expect(block.fix?.hasPrefix("The job already has workspace-write.") == workspaceWrite, "\(config)")
    }

    /// A step that changes the mode changes it where the job sets it: `--permission`, or the extra argument that sets
    /// it, which the step rewrites in place of adding a second one that Codex would refuse.
    @Test(arguments: [
        ("no mode", settings(nil), firstWorkspaceWrite),
        ("--permission", settings("read-only"), firstWorkspaceWrite),
        ("--permission beats -c sandbox_mode", settings("read-only", ["-c", "sandbox_mode=danger-full-access"]), firstWorkspaceWrite),
        ("-s", settings(nil, ["-s", "read-only"]), firstInExtraArgs("--extra-arg=-s --extra-arg=workspace-write")),
        ("--sandbox", settings(nil, ["--sandbox", "read-only"]), firstInExtraArgs("--extra-arg=--sandbox --extra-arg=workspace-write")),
        ("--sandbox= between other arguments", settings(nil, ["--ignore-rules", "--sandbox=read-only", "--ignore-user-config"]),
         firstInExtraArgs("--extra-arg=--ignore-rules --extra-arg=--sandbox=workspace-write --extra-arg=--ignore-user-config")),
        ("-s with the mode attached", settings(nil, ["-sread-only"]), firstInExtraArgs("--extra-arg=-sworkspace-write")),
        ("-s= with the mode attached", settings(nil, ["-s=read-only"]), firstInExtraArgs("--extra-arg=-s=workspace-write")),
        ("-c sandbox_mode", settings(nil, ["-c", "sandbox_mode=read-only"]), firstInExtraArgs("--extra-arg=-c --extra-arg=sandbox_mode=workspace-write")),
        ("--config= sandbox_mode in quotes", settings(nil, [#"--config=sandbox_mode="read-only""#]), firstInExtraArgs("--extra-arg=--config=sandbox_mode=workspace-write")),
        ("the last of two -c settings", settings(nil, ["-c", "model_verbosity=low", "-c", "sandbox_mode = 'read-only'"]),
         firstInExtraArgs("--extra-arg=-c --extra-arg=model_verbosity=low --extra-arg=-c --extra-arg=sandbox_mode=workspace-write")),
        ("the last of two -c sandbox_mode", settings(nil, ["-c", "sandbox_mode=workspace-write", "-c", "sandbox_mode=read-only"]),
         firstInExtraArgs("--extra-arg=-c --extra-arg=sandbox_mode=workspace-write --extra-arg=-c --extra-arg=sandbox_mode=workspace-write")),
        ("-s beats -c sandbox_mode", settings(nil, ["-c", "sandbox_mode=workspace-write", "-s", "read-only"]),
         firstInExtraArgs("--extra-arg=-c --extra-arg=sandbox_mode=workspace-write --extra-arg=-s --extra-arg=workspace-write")),
        ("an empty argument, which is a word of its own", settings(nil, ["--ignore-rules", "", "-s", "read-only"]),
         firstInExtraArgs("--extra-arg=--ignore-rules --extra-arg '' --extra-arg=-s --extra-arg=workspace-write")),
        ("an argument with a space and quotes, which the step quotes", settings(nil, ["-c", "developer_instructions='be brief'", "-s", "read-only"]),
         firstInExtraArgs(#"--extra-arg=-c --extra-arg='developer_instructions='\''be brief'\''' --extra-arg=-s --extra-arg=workspace-write"#)),
        ("an argument that starts with a combining mark, which would join the = and is a word of its own", settings(nil, ["\u{301}abc", "-s", "read-only"]),
         firstInExtraArgs("--extra-arg '\u{301}abc' --extra-arg=-s --extra-arg=workspace-write")),
        ("an argument that starts with =, which zsh would read as a program's path", settings(nil, ["=ls", "-s", "read-only"]),
         firstInExtraArgs("--extra-arg='=ls' --extra-arg=-s --extra-arg=workspace-write")),
        ("an argument with :=, which zsh with MAGIC_EQUAL_SUBST would read as a program's path", settings(nil, ["-c", "x=a:=ls", "-s", "read-only"]),
         firstInExtraArgs("--extra-arg=-c --extra-arg='x=a:=ls' --extra-arg=-s --extra-arg=workspace-write")),
    ] as [(String, JobSettings, String)])
    func theFirstStepChangesTheModeWhereTheJobSetsIt(_ rule: String, settings: JobSettings, first: String) {
        let expected = [first, network, commit, otherFolder].joined(separator: " ")
        #expect(block(settings) == .blocked(Block(reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.", fix: expected)), "\(rule)")
    }

    /// jugi cleans a block's text before it prints it, so a command in it would change an argument that holds a
    /// character that cleaning removes or replaces. The first step then says in words what to change.
    @Test(arguments: [
        ("a colour escape", ["-c", "developer_instructions='\u{1B}[31mred\u{1B}[0m'"]),
        ("a right-to-left override", ["--add-dir=/tmp/\u{202E}evil"]),
        ("an OSC 52 clipboard sequence", ["-c", "developer_instructions='\u{1B}]52;c;cHduZWQ=\u{7}'"]),
        ("a lone carriage return", ["--add-dir=/tmp/a\rb"]),
        ("a carriage return before a line break", ["-c", "developer_instructions=\"\"\"a\r\nb\"\"\""]),
        ("a delete character", ["--add-dir=/tmp/del\u{7F}x"]),
        ("a C1 control", ["--add-dir=/tmp/c1\u{9B}31mx"]),
    ])
    func theFirstStepNamesNoCommandForAnArgumentThatJugiDoesNotPrint(_ rule: String, other: [String]) {
        let first = "Codex allows writes and the network only in workspace-write, and the job sets the sandbox mode with -s read-only in its extra arguments, so first change that to -s workspace-write, giving every argument again with jugi edit nightly-sync --extra-arg. jugi prints no command for this, because an argument holds a character that it does not print."
        let job = settings(nil, other + ["-s", "read-only"])
        #expect(block(job) == .blocked(Block(reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.", fix: [first, network, commit, otherFolder].joined(separator: " "))), "\(rule)")
        let mode = settings(nil, other + ["-c", "sandbox_mode=read-only"])
        guard case .blocked(let changed) = block(mode), let text = changed.fix else { Issue.record("no fix"); return }
        #expect(text.hasPrefix("Codex allows writes and the network only in workspace-write, and the job sets the sandbox mode with -c sandbox_mode=read-only in its extra arguments, so first change that to -c sandbox_mode=workspace-write, giving"), "\(rule)")
        #expect(steps(of: text).allSatisfy { $0.allSatisfy { !$0.hasPrefix("--extra-arg") } }, "\(rule): \(text)")
    }

    /// The step for commits says in words what to add when the path of the .git folder holds a character that jugi
    /// does not print.
    @Test func theCommitStepNamesNoCommandForAPathThatJugiDoesNotPrint() {
        let hostile = workingFolder("it's a $dir `x` ;\u{202E}", git: true)
        let words = "To commit in its working folder, add --add-dir and its .git folder to the job's extra arguments with jugi edit nightly-sync --add-extra-arg. jugi prints no command for this, because the folder's path holds a character that it does not print."
        #expect(block(settings("workspace-write", cwd: hostile)) == .blocked(Block(
            reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.",
            fix: ["The job already has workspace-write.", network, words, otherFolder].joined(separator: " ")
        )))
        let quoted = workingFolder("it's a $dir `x` ;", git: true)
        let commit = "To commit in its working folder, run jugi edit nightly-sync --add-extra-arg=--add-dir --add-extra-arg='\(quoted.replacingOccurrences(of: "'", with: #"'\''"#))/.git'."
        #expect(block(settings("workspace-write", cwd: quoted)) == .blocked(Block(
            reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.",
            fix: ["The job already has workspace-write.", network, commit, otherFolder].joined(separator: " ")
        )))
    }

    @Test func approveForMeRunsInWorkspaceWrite() {
        let expected = ["The job already has workspace-write.", network, commit, otherFolder].joined(separator: " ")
        #expect(block(settings(nil, ["--approve-for-me"])) == .blocked(Block(reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.", fix: expected)))
        #expect(stdin(settings(nil, ["--not-so-yolo"])).contains(codexSandboxInstruction))
    }

    /// Each way a job can set its mode, followed through every step of its text in order, as jugi edit applies them.
    /// After each step Codex still accepts the job. After the last one the job keeps its other extra arguments, and a
    /// new block names nothing but another folder.
    @Test(arguments: [
        (settings(nil), []), (settings("read-only"), []), (settings("workspace-write"), []), (settings("danger-full-access"), []),
        (settings(nil, ["--ignore-rules", "-s", "read-only"]), ["--ignore-rules"]),
        (settings(nil, ["--sandbox", "read-only", "--ignore-rules"]), ["--ignore-rules"]),
        (settings(nil, ["--sandbox=read-only"]), []), (settings(nil, ["-sread-only"]), []),
        (settings(nil, ["-c", "sandbox_mode=read-only"]), []),
        (settings(nil, ["--config=sandbox_mode='read-only'", "--add-dir", "/data/in"]), ["--add-dir", "/data/in"]),
        (settings(nil, ["--approve-for-me"]), ["--approve-for-me"]), (settings(nil, ["--yolo"]), ["--yolo"]),
        (settings("read-only", ["--dangerously-bypass-approvals-and-sandbox"]), ["--dangerously-bypass-approvals-and-sandbox"]),
        (settings(nil, openNetwork), openNetwork),
        (settings(nil, ["--ignore-rules", "", "-s", "read-only"]), ["--ignore-rules", ""]),
        (settings(nil, ["\u{301}abc", "-s", "read-only"]), ["\u{301}abc"]),
        (settings(nil, ["=ls", "-s", "read-only"]), ["=ls"]),
    ] as [(JobSettings, [String])])
    func followingEveryStepInOrderGivesAJobThatCodexAccepts(_ start: JobSettings, others: [String]) {
        guard case .blocked(let first) = block(start), let text = first.fix else { Issue.record("no fix"); return }
        var job = start
        for step in steps(of: text) {
            applyEdit(step, to: &job)
            #expect(codex.refusal(for: job) == nil, "\(start.extraArgs): \(step) gives a job that Codex refuses")
        }
        #expect(others.allSatisfy(job.extraArgs.contains), "\(start.extraArgs) became \(job.extraArgs)")
        let fullAccess = start.permission == "danger-full-access" || others.contains { $0 == "--yolo" || $0 == "--dangerously-bypass-approvals-and-sandbox" }
        guard case .blocked(let next) = block(job) else { Issue.record("not blocked"); return }
        #expect(next.fix == (fullAccess ? withoutSandbox : "The job already has workspace-write, the network, and \(site)/.git. " + otherFolder), "\(start.extraArgs) after \(text)")
    }

    /// Codex refuses a command line that sets its mode twice: two sandbox options, `--approve-for-me` with a sandbox
    /// option or the bypass flag, or one flag twice. jugi passes `--permission` as `-s`, so it counts as one.
    @Test(arguments: [
        ("--permission and -s", settings("read-only", ["-s", "workspace-write"]), "--permission read-only", "-s workspace-write"),
        ("--permission and --sandbox=", settings("workspace-write", ["--ignore-rules", "--sandbox=read-only"]), "--permission workspace-write", "--sandbox=read-only"),
        ("--permission and --approve-for-me", settings("read-only", ["--approve-for-me"]), "--permission read-only", "--approve-for-me"),
        ("two sandbox options", settings(nil, ["-s", "read-only", "-sworkspace-write"]), "-s read-only", "-sworkspace-write"),
        ("--approve-for-me and the bypass flag", settings(nil, ["--yolo", "--not-so-yolo"]), "--yolo", "--not-so-yolo"),
        ("--approve-for-me twice", settings(nil, ["--approve-for-me", "--not-so-yolo"]), "--approve-for-me", "--not-so-yolo"),
        ("the bypass flag twice", settings(nil, ["--yolo", "--dangerously-bypass-approvals-and-sandbox"]), "--yolo", "--dangerously-bypass-approvals-and-sandbox"),
    ] as [(String, JobSettings, String, String)])
    func codexRefusesAModeThatIsSetTwice(_ rule: String, settings: JobSettings, first: String, second: String) {
        let twice = "The job would set Codex's sandbox twice, with \(first) and with \(second) in its extra arguments, and Codex refuses to start like that."
        let keep = first.hasPrefix("--permission ")
            ? " Keep --permission and leave \(second) out of the extra arguments, or clear --permission with --permission '' and keep \(second)."
            : " Keep one of them and leave the other out of the extra arguments."
        #expect(codex.refusal(for: settings) == twice + keep, "\(rule)")
    }

    /// Codex accepts these: the bypass flag beats a sandbox option, and a `-c` setting is only a default that the last
    /// one of, an option, or `--approve-for-me` beats.
    @Test(arguments: [
        settings("read-only", ["--yolo"]), settings("read-only", ["-c", "sandbox_mode=workspace-write"]),
        settings(nil, ["-c", "sandbox_mode=read-only", "-c", "sandbox_mode=workspace-write"]),
        settings(nil, ["--approve-for-me", "-c", "sandbox_mode=read-only"]), settings("workspace-write", ["--add-dir", "/data/in"]),
        settings("", ["-s", "read-only"]), settings(" ", ["--approve-for-me"]),
    ])
    func codexAcceptsAModeThatOnlyOneOptionSets(_ settings: JobSettings) {
        #expect(codex.refusal(for: settings) == nil, "\(settings.permission ?? "nil") \(settings.extraArgs)")
    }

    /// `--` ends Codex's options, and Codex takes the word after it as the prompt, as `codex exec` of codex-cli 0.174.0
    /// showed. Codex takes no `--` as the value in the next argument either, so `-s --` ends them too.
    @Test(arguments: [
        settings("read-only", ["--", "--approve-for-me"]), settings(nil, ["-s", "read-only", "--", "--sandbox=workspace-write"]),
        settings("read-only", ["--", "-sworkspace-write"]), settings(nil, ["--yolo", "--", "--not-so-yolo"]),
        settings("read-only", ["--add-dir", "--", "--approve-for-me"]),
    ])
    func codexReadsNoOptionAfterTheEndOfItsOptions(_ settings: JobSettings) {
        #expect(codex.refusal(for: settings) == nil, "\(settings.permission ?? "nil") \(settings.extraArgs)")
    }

    /// A `--` after `=` is the value of its option and ends nothing.
    @Test func aValueOfTwoDashesEndsNoOptions() {
        let twice = "The job would set Codex's sandbox twice, with -s read-only and with -sworkspace-write in its extra arguments, and Codex refuses to start like that. Keep one of them and leave the other out of the extra arguments."
        #expect(codex.refusal(for: settings(nil, ["--add-dir=--", "-s", "read-only", "-sworkspace-write"])) == twice)
        let job = settings("workspace-write", ["--add-dir=--"] + openNetwork)
        #expect(block(job) == .blocked(Block(
            reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.",
            fix: ["The job already has workspace-write and the network.", commit, otherFolder].joined(separator: " ")
        )))
    }

    /// The text claims nothing that an option after `--` would give. jugi edit --add-extra-arg adds at the end, after the
    /// `--`, where Codex refuses an option, so the steps that add one say in words what goes before it.
    @Test func theTextReadsNoOptionAfterTheEndOfCodexsOptions() {
        let lead = "Codex reads no option after the -- in the job's extra arguments, and jugi edit --add-extra-arg adds at the end, so to add an option, give every argument again with jugi edit nightly-sync --extra-arg."
        let words = [
            "For the network, add -c sandbox_workspace_write.network_access=true before the --.",
            "To commit in its working folder, add --add-dir \(site)/.git before the --.",
            "To write in another folder, add --add-dir and the folder before the --.",
        ]
        let mode = settings(nil, ["-s", "read-only", "--", "--sandbox=workspace-write"])
        let first = firstInExtraArgs("--extra-arg=-s --extra-arg=workspace-write --extra-arg=-- --extra-arg=--sandbox=workspace-write")
        #expect(block(mode) == .blocked(Block(
            reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.", fix: ([first, lead] + words).joined(separator: " ")
        )))
        for after in [["--add-dir=.git"], ["--yolo"], ["-c"], []] {
            let job = settings("workspace-write", ["--"] + after)
            #expect(block(job) == .blocked(Block(
                reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.",
                fix: (["The job already has workspace-write.", lead] + words).joined(separator: " ")
            )), "\(after)")
        }
        let hostile = workingFolder("it's \u{202E}", git: true)
        #expect(block(settings("workspace-write", ["--"], cwd: hostile)) == .blocked(Block(
            reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.",
            fix: ["The job already has workspace-write.", lead, words[0], "To commit in its working folder, add --add-dir and its .git folder before the --.", words[2]].joined(separator: " ")
        )))
    }

    @Test func claudeCodeRefusesNothingThatJugiKnowsOf() {
        var job = settings("manual", ["--permission-mode", "plan"])
        job.agent = .claude
        #expect(claude.refusal(for: job) == nil)
    }
}

/// The `jugi edit` commands of a text, each as the options after the job id, with `<folder>` filled in.
private func steps(of text: String) -> [[String]] {
    text.components(separatedBy: "run jugi edit nightly-sync ").dropFirst().map { rest in
        let command = rest.components(separatedBy: ". ").first!.replacingOccurrences(of: "<folder>", with: "/data/out")
        return shellWords(command.hasSuffix(".") ? String(command.dropLast()) : command)
    }
}

/// Splits a command line as sh does, for the quoting that a text uses. sh reads bytes, so a quote stays a quote when
/// a combining mark after it joins it into one character.
private func shellWords(_ line: String) -> [String] {
    var words: [String] = []
    var word: String.UnicodeScalarView?
    var quoted = false
    var scalars = ArraySlice(line.unicodeScalars)
    while let scalar = scalars.popFirst() {
        if quoted {
            if scalar == "'" { quoted = false } else { word!.append(scalar) }
        } else if scalar == "'" {
            quoted = true
            word = word ?? .init()
        } else if scalar == " " {
            if let done = word { words.append(String(done)) }
            word = nil
        } else {
            word = word ?? .init()
            word!.append(scalar == "\\" ? scalars.popFirst()! : scalar)
        }
    }
    if let done = word { words.append(String(done)) }
    return words
}

/// What jugi edit does with the options that a text names: `--extra-arg` replaces the list, then `--add-extra-arg` adds.
/// jugi's parser takes an option's value after `=` or in the next word, and it takes `--option=` with nothing after the
/// `=` as the option alone, so the next word is its value then too.
private func applyEdit(_ options: [String], to settings: inout JobSettings) {
    var replaced: [String]?
    var added: [String] = []
    var options = options[...]
    while let option = options.popFirst() {
        let parts = option.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let value = parts.count == 2 && !parts[1].isEmpty ? parts[1] : options.popFirst() ?? ""
        switch parts[0] {
        case "--permission": settings.permission = value
        case "--extra-arg": replaced = (replaced ?? []) + [value]
        case "--add-extra-arg": added.append(value)
        default: Issue.record("jugi edit does not take \(option)")
        }
    }
    if let replaced { settings.extraArgs = replaced }
    settings.extraArgs += added
}
