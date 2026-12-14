import Foundation
@testable import JugiCore
import Testing

private let claude = try! #require(Agent.claude.adapter)
private let codex = try! #require(Agent.codex.adapter)
private let jobID = try! JobID("inbox-digest")

private func settings(_ agent: Agent, permission: String? = nil, extraArgs: [String] = []) -> JobSettings {
    var settings = JobSettings(name: "Inbox digest", schedule: .hourly, cwd: "/work/digest")
    settings.agent = agent
    settings.permission = permission
    settings.extraArgs = extraArgs
    return settings
}

private func json(_ object: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys), as: UTF8.self)
}

private func codexBlock(reason: String = "permission", on: String) -> Outcome {
    let report = json(["outcome": "blocked", "blocked_reason": reason, "blocked_on": on, "summary": "Denied."])
    let events = json(["type": "item.completed", "item": ["type": "agent_message", "text": report]]) + "\n"
    return codex.read(status: .code(0), events: Data(events.utf8), stderr: Data(), job: jobID, settings: settings(.codex, permission: "workspace-write")).outcome
}

/// A Claude Code run of `turns` whose agent then reported a block on `on`.
private func claudeBlock(
    _ turns: [[(StreamCall, CallEnding)]], reason: String = "permission", on: String = "Bash tool", summary: String = "The call needs approval.",
    servers: [(name: String, status: String)] = [], text: String? = nil, unseenDenials: [StreamCall] = [], extraArgs: [String] = [],
    denialsIn records: Set<DenialRecord> = [.event, .result], messageIDs: Bool = true
) -> Outcome {
    let report = blockedReport(reason, on: on, summary: summary)
    let events = claudeStream(servers: servers, turns: turns, text: text, report: report, unseenDenials: unseenDenials, denialsIn: records, messageIDs: messageIDs)
    return claude.read(status: .code(0), events: events, stderr: Data(), job: jobID, settings: settings(.claude, permission: "manual", extraArgs: extraArgs)).outcome
}

private var touch: StreamCall { .bash("toolu_touch", "touch notes.txt") }
private var clean: StreamCall { .bash("toolu_clean", "rm -rf build") }
private var readRepository: StreamCall { .bash("toolu_gh", "gh api repos/acme/site") }
private let forbidden = CallEnding.failed("gh: Resource not accessible by personal access token (HTTP 403)")

private func allowing(_ rules: String..., subject: String = "it") -> String {
    "To allow \(subject), run jugi edit inbox-digest --add-extra-arg=--allowedTools " + rules.map { "--add-extra-arg=" + $0 }.joined(separator: " ") + "."
}

struct PermissionRulesTests {
    /// The names of a block that count as Codex's sandbox: those that start with the name, in any case.
    @Test(arguments: [
        ("Codex sandbox", true),
        ("codex SANDBOX", true),
        ("Codex sandbox (network)", true),
        ("  Codex   sandbox ", true),
        ("PayPal sandbox", false),
        ("sandbox", false),
        ("Codex", false),
        ("the Codex sandbox", false),
    ])
    func aNameCountsWhenItStartsWithTheNameOfTheRules(on: String, counts: Bool) {
        guard case .blocked(let block) = codexBlock(on: on) else { Issue.record("not blocked"); return }
        #expect((block.fix != nil) == counts, "\(on)")
    }

    @Test func onlyAPermissionBlockOnTheRulesGetsTheirText() {
        guard case .blocked(let login) = codexBlock(reason: "authentication", on: "Codex sandbox"),
              case .blocked(let scope) = codexBlock(on: "GitHub CLI") else { Issue.record("not blocked"); return }
        #expect(login.fix == nil && scope.fix == nil)
    }

    /// The agent stops at the failure that its report is about, so a block goes on Claude Code's permissions when a
    /// call of the agent's last turn before the report was denied by Claude Code's rules, whatever name the agent
    /// gave. Its text allows the denied calls of that turn, and no others.
    @Test func aCallDeniedInTheLastTurnBlocksOnThePermissionsWithTheRuleThatAllowsIt() {
        #expect(claudeBlock([[(StreamCall.bash("toolu_ls", "ls"), .succeeded)], [(touch, .denied)]]) == .blocked(Block(
            reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(touch notes.txt)'")
        )))
        let fetch = StreamCall(id: "toolu_fetch", tool: "WebFetch", input: ["url": "https://example.com"])
        #expect(claudeBlock([[(clean, .denied)], [(touch, .denied), (fetch, .denied), (StreamCall.bash("toolu_again", "touch notes.txt"), .denied)]], on: "Linear")
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(touch notes.txt)'", "WebFetch"))))
        #expect(claudeBlock([[(touch, .denied), (StreamCall.bash("toolu_ls", "ls"), .succeeded)]])
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(touch notes.txt)'"))))
    }

    /// Claude Code records a denial in a `permission_denied` event and in the result's `permission_denials`, and either
    /// record is enough.
    @Test(arguments: [DenialRecord.event, .result])
    func eitherRecordOfADenialIsEnough(record: DenialRecord) {
        #expect(claudeBlock([[(touch, .denied)]], denialsIn: [record])
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(touch notes.txt)'"))))
    }

    /// Claude Code writes each call of a turn as an event with the turn's message id. An event without one is a turn
    /// of its own, so a call that an earlier event made is not in the last turn.
    @Test func anEventWithoutAMessageIDIsATurnOfItsOwn() {
        let ls = StreamCall.bash("toolu_ls", "ls")
        #expect(claudeBlock([[(touch, .denied), (ls, .succeeded)]], messageIDs: false)
            == .blocked(Block(reason: .permission, on: "Bash tool", detail: "The call needs approval.")))
        #expect(claudeBlock([[(ls, .succeeded), (touch, .denied)]], messageIDs: false)
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(touch notes.txt)'"))))
    }

    /// The verifier's case: a denied call, then a call that failed for another reason, which the report is about.
    @Test func aDeniedCallThatTheAgentWentOnFromIsNotWhatTheBlockIsAbout() {
        let report = "The GitHub token has no repo scope, so gh api repos/acme/site returned HTTP 403."
        #expect(claudeBlock([[(clean, .denied)], [(readRepository, forbidden)]], on: "GitHub CLI", summary: report, extraArgs: ["--allowedTools", "Bash(gh api:*)"])
            == .blocked(Block(reason: .permission, on: "GitHub CLI", detail: report)))
        #expect(claudeBlock([[(touch, .denied)], [(StreamCall(id: "toolu_write", tool: "Write", input: ["file_path": "/work/digest/notes.txt"]), .succeeded)]], on: "GitHub API")
            == .blocked(Block(reason: .permission, on: "GitHub API", detail: "The call needs approval.")))
    }

    /// An agent often checks a call in the same turn as the call, as the model of p3 check 8 did in six of its seven
    /// blocked runs: it sent `touch` and a check of the same file together, Claude Code denied `touch`, and the check
    /// failed because the file was not there. A call of the last turn that failed and names a word that a denied call
    /// of that turn names failed because of the denial, so the block is about the denial. The programs of a command
    /// and its options do not count, a word in quotes counts without them, and a path counts by its last part too. A
    /// pattern of the shell names each word that it matches, and a word that grep looks for in a list from a pipe names
    /// each word that holds it: the last four are the spellings of the check that the verifier found lost the rule.
    @Test(arguments: [
        ("ls -l jugi-live-mark.txt", "Exit code 1\nls: jugi-live-mark.txt: No such file or directory"),
        ("test -f jugi-live-mark.txt && echo EXISTS", "Exit code 1"),
        ("ls -l /work/digest/jugi-live-mark.txt", "Exit code 1\nls: /work/digest/jugi-live-mark.txt: No such file or directory"),
        ("ls -l 'jugi-live-mark.txt'", "Exit code 1\nls: jugi-live-mark.txt: No such file or directory"),
        (#"test -f "jugi-live-mark.txt" && echo EXISTS"#, "Exit code 1"),
        ("ls jugi-live-mark*", "Exit code 1\nls: jugi-live-mark*: No such file or directory"),
        ("ls *.txt", "Exit code 1\nls: *.txt: No such file or directory"),
        ("find . -maxdepth 1 -name 'jugi-live-mark*' | grep .", "Exit code 1"),
        ("ls -la | grep jugi-live-mark", "Exit code 1"),
    ])
    func aCheckThatTheDenialMadeFailInTheSameTurnLeavesTheBlockOnTheDenial(check: String, error: String) {
        let mark = StreamCall.bash("toolu_mark", "touch jugi-live-mark.txt")
        #expect(claudeBlock([[(mark, .denied), (StreamCall.bash("toolu_check", check), .failed(error))]], on: "Bash shell")
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(touch jugi-live-mark.txt)'"))))
    }

    /// A pattern that matches no word of the denied call, a word that grep looks for that no word of it holds, and a
    /// file that grep reads, which counts by its whole name only, tie nothing to the denial. Neither does a grep after
    /// `||`, which reads no list, a grep for `.`, which has no letter or digit, a grep after a pipe that is given a
    /// file, which it reads instead of the pipe, or a program other than grep after a pipe.
    @Test(arguments: [
        "ls *.md", "ls notes", "git log --oneline | grep fix", "grep -c TODO *.md", "grep TODO notes", "ls -la || grep notes",
        "find . -name x | grep .", "ls -la | grep notes app.log", "ls -la | tee notes", "ls | grep -e notes app.log",
    ])
    func aPatternThatMatchesNothingOfTheDenialTiesNothing(check: String) {
        #expect(claudeBlock([[(touch, .denied), (StreamCall.bash("toolu_check", check), .failed("Exit code 1"))]], on: "Bash shell")
            == .blocked(Block(reason: .permission, on: "Bash shell", detail: "The call needs approval.")), "\(check)")
    }

    /// The last part of a path such as `tests/*` is `*`, which has no letter or digit, so it names nothing. The word
    /// that a grep looks for names a file only when grep reads the names that the command before it in a pipe lists: a
    /// grep that reads files names them by their names, as any other call does. So each of these checks, which failed
    /// beside a denial of something else, failed for its own reason. The verifier's cases.
    @Test(arguments: [
        ("touch notes.txt", "cat /etc/sudoers.d/*", "cat: /etc/sudoers.d/*: Permission denied"),
        ("touch notes.txt", "ls -l /var/db/sudo/*", "ls: /var/db/sudo: Permission denied"),
        ("rm -rf build", "python3 -m pytest tests/*", "3 failed, 10 passed"),
        ("git commit -am wip", "npx eslint src/*", "12 problems (12 errors, 0 warnings)"),
        ("touch test.log", "grep -rn test src/", "grep: src/: Permission denied"),
        ("touch error.log", "grep -q error app.log", "grep: app.log: No such file or directory"),
    ])
    func aFailureOfOtherFilesBesideADenialKeepsTheAgentsName(denied: String, check: String, error: String) {
        #expect(claudeBlock([[(StreamCall.bash("toolu_denied", denied), .denied), (StreamCall.bash("toolu_check", check), .failed(error))]], on: "Bash shell")
            == .blocked(Block(reason: .permission, on: "Bash shell", detail: "The call needs approval.")), "\(check)")
    }

    /// The spellings of the verifier's cases that round 2 meant to tie to the denial, a pattern with a folder, which
    /// names a file by its last part, a grep after `|&`, which pipes standard error too, and grep called by its path
    /// and as rg.
    @Test(arguments: [
        "ls *.txt", "ls -la | grep notes", "find . -name 'notes*'", "ls /work/digest/notes*", "ls -la |& grep notes",
        "ls -la | /usr/bin/grep notes", "ls -la | rg notes", "find . -type f | grep notes",
    ])
    func aCheckOfTheDeniedFileBySomeOtherSpellingLeavesTheBlockOnTheDenial(check: String) {
        #expect(claudeBlock([[(touch, .denied), (StreamCall.bash("toolu_check", check), .failed("Exit code 1"))]], on: "Bash shell")
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(touch notes.txt)'"))), "\(check)")
    }

    /// Each value of `-e` is a word that grep looks for, so a check with two of them ties to the denial by either. The
    /// verifier's case, which lost the rule when the values counted as grep's pattern and a file.
    @Test(arguments: [
        "ls | grep -e notes -e todo", "ls | grep -e todo -e notes", "ls | grep -e notes", "ls | grep --regexp notes -e todo",
        "ls | grep --regexp=notes",
    ])
    func eachPatternOfAGrepCounts(check: String) {
        #expect(claudeBlock([[(touch, .denied), (StreamCall.bash("toolu_check", check), .failed("Exit code 1"))]], on: "Bash shell")
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(touch notes.txt)'"))), "\(check)")
    }

    /// A grep reads names only after `ls` or `find`. After another command it reads what that command prints, such as
    /// the lines of a file, a log, or a list of processes, in which the word that it looks for names no file. So a
    /// check like that, which failed beside a denial, failed for its own reason. The verifier's cases.
    @Test(arguments: [
        ("touch error.log", "cat notes.txt | grep error", "Exit code 1"),
        ("touch error.log", "cat notes.txt | grep error", "Exit code 1\ncat: notes.txt: Permission denied"),
        ("touch error.log", "git log --oneline | grep error", "Exit code 1\nfatal: not a git repository (or any of the parent directories): .git"),
        ("touch node.pid", "ps aux | grep node", "Exit code 1"),
        ("touch error.log", "cat app.log | grep -v debug | grep error", "Exit code 1"),
    ])
    func aGrepAfterACommandThatPrintsWhatFilesHoldTiesNothing(denied: String, check: String, error: String) {
        #expect(claudeBlock([[(StreamCall.bash("toolu_denied", denied), .denied), (StreamCall.bash("toolu_check", check), .failed(error))]], on: "Bash shell")
            == .blocked(Block(reason: .permission, on: "Bash shell", detail: "The call needs approval.")), "\(check)")
    }

    /// A call of another tool names its path, also by its last part: a failed check of the file that a denied Write
    /// would have made failed because of the denial, and so did a failed Read of the file that a denied command makes.
    @Test func aCallOfAnotherToolNamesItsPath() {
        let write = StreamCall(id: "toolu_write", tool: "Write", input: ["file_path": "/work/digest/notes.txt", "content": "Notes"])
        let check = StreamCall.bash("toolu_check", "cat notes.txt")
        #expect(claudeBlock([[(write, .denied), (check, .failed("Exit code 1\ncat: notes.txt: No such file or directory"))]], on: "Bash shell")
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("Write"))))
        let read = StreamCall(id: "toolu_read", tool: "Read", input: ["file_path": "/work/digest/notes.txt"])
        #expect(claudeBlock([[(touch, .denied), (read, .failed("File does not exist."))]], on: "Read tool")
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(touch notes.txt)'"))))
    }

    /// The program of each command of a call names nothing, also after `;`, `&&`, `|`, or a line break, so a failed
    /// call that names only such a program failed for another reason.
    @Test(arguments: ["; ", " && ", " | ", "\n"])
    func aProgramAfterASeparatorNamesNothing(separator: String) {
        let denied = StreamCall.bash("toolu_denied", "cd /work/digest\(separator)touch notes.txt")
        let check = StreamCall.bash("toolu_check", "command -v touch")
        #expect(claudeBlock([[(denied, .denied), (check, .failed("Exit code 1"))]], on: "Bash shell")
            == .blocked(Block(reason: .permission, on: "Bash shell", detail: "The call needs approval.")), "\(separator.debugDescription)")
    }

    /// A call of the last turn that failed and names nothing that a denied call names failed for another reason, which
    /// the report may be about, so the block keeps the agent's name and gets no rule. A program, an option, or a word
    /// without a letter or digit, such as `.`, that both calls hold does not tie them.
    @Test func aFailureOfTheSameTurnThatNamesNothingOfTheDenialKeepsTheAgentsName() {
        #expect(claudeBlock([[(clean, .denied), (readRepository, forbidden)]], on: "GitHub CLI")
            == .blocked(Block(reason: .permission, on: "GitHub CLI", detail: "The call needs approval.")))
        let failedPush = CallEnding.failed("fatal: Authentication failed for the remote")
        for (denied, push) in [
            ("git commit -m notes", "git push origin main"),
            ("rm -f build.log", "gh api -f query=viewer graphql"),
            ("rsync -a build/ .", "git -C . push"),
        ] {
            #expect(claudeBlock([[(StreamCall.bash("toolu_denied", denied), .denied), (StreamCall.bash("toolu_push", push), failedPush)]], on: "git remote")
                == .blocked(Block(reason: .permission, on: "git remote", detail: "The call needs approval.")), "\(denied); \(push)")
        }
    }

    /// A denial that the stream shows no call for is no call that the report is about. c36 of the verifier's cases also
    /// names a server that needs a login, so the block gets the server's text.
    @Test func aDenialWithoutItsCallInTheStreamIsNotWhatTheBlockIsAbout() {
        let servers = [("plugin:linear:linear", "needs-auth"), ("claude.ai Gmail", "needs-auth"), ("github", "needs-auth"), ("git", "needs-auth"), ("slack", "connected")]
        #expect(claudeBlock([], on: "GitHub", summary: "Could not read the data.", servers: servers, text: "Working: Could not read the data.", unseenDenials: [clean])
            == .blocked(Block(reason: .permission, on: "GitHub", detail: "Could not read the data.",
                              fix: "To log in to the MCP server github, run claude mcp login github in /work/digest, or run claude there and use /mcp.")))
        #expect(claudeBlock([], on: "GitHub API", unseenDenials: [clean]) == .blocked(Block(reason: .permission, on: "GitHub API", detail: "The call needs approval.")))
    }

    /// The calls that Claude Code's rules denied in the agent's last turn stopped it, and a login would not let them
    /// run, so a block that also names a server that needs a login gets both fixes, the login first, each in a sentence
    /// of its own. The rule's sentence then names the denied call, which "it" after the login would not. The verifier's
    /// cases: a denied git push on "GitHub", a denied command and a denied curl of the API beside a Linear server that
    /// needs a login. "GitHub (git push)" after git push names no server, so it gets the rule alone.
    @Test(arguments: [
        ("GitHub", "git push origin main", "github"),
        ("Linear MCP server", "rm -rf build", "plugin:linear:linear"),
        ("Linear", "curl -s https://api.linear.app/graphql", "plugin:linear:linear"),
    ])
    func aDenialThatStoppedTheAgentAndAServerThatNeedsALoginEachGetTheirFix(on: String, command: String, server: String) {
        let login = "To log in to the MCP server \(server), run claude mcp login \(server) in /work/digest, or run claude there and use /mcp."
        let rule = "'Bash(\(command))'"
        #expect(claudeBlock([[(StreamCall.bash("toolu_denied", command), .denied)]], on: on, servers: [(server, "needs-auth")]) == .blocked(Block(
            reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: login + " " + allowing(rule, subject: "the denied call")
        )), "\(on)")
    }

    /// After a login, the rule's sentence names the denied calls when there are more than one, and so does the sentence
    /// that gives a rule in words.
    @Test func aRuleAfterALoginNamesTheDeniedCalls() {
        let login = "To log in to the MCP server github, run claude mcp login github in /work/digest, or run claude there and use /mcp."
        let push = StreamCall.bash("toolu_push", "git push origin main")
        #expect(claudeBlock([[(touch, .denied), (push, .denied)]], on: "GitHub", servers: [("github", "needs-auth")]) == .blocked(Block(
            reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.",
            fix: login + " " + allowing("'Bash(touch notes.txt)'", "'Bash(git push origin main)'", subject: "the denied calls")
        )))
        let form = "A shell command's rule is Bash(<command>) with its exact command, and another tool's rule is the tool's name."
        let words = "To allow the denied call, add --allowedTools and the rule of the denied call to the job's extra arguments with jugi edit inbox-digest --add-extra-arg. \(form) jugi prints no command for this, because the rule holds a character that it does not print."
        #expect(claudeBlock([[(StreamCall.bash("toolu_odd", "touch del\u{7F}x"), .denied)]], on: "GitHub", servers: [("github", "needs-auth")]) == .blocked(Block(
            reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: login + " " + words
        )))
    }

    /// A block that names the denied command by its program is about that command alone. A note that holds only an
    /// argument of it names the server whose login a block on the platform needs, so that block gets the login too.
    @Test func aBlockThatNamesTheProgramOfTheDeniedCommandGetsTheRuleAlone() {
        let login = "To log in to the MCP server github, run claude mcp login github in /work/digest, or run claude there and use /mcp."
        let push = StreamCall.bash("toolu_push", "git push origin main")
        #expect(claudeBlock([[(push, .denied)]], on: "GitHub (git push)", servers: [("github", "needs-auth")]) == .blocked(Block(
            reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: allowing("'Bash(git push origin main)'")
        )))
        #expect(claudeBlock([[(push, .denied)]], on: "GitHub (push rejected)", servers: [("github", "needs-auth")]) == .blocked(Block(
            reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.",
            fix: login + " " + allowing("'Bash(git push origin main)'", subject: "the denied call")
        )))
    }

    /// A server that needs a login offers the agent no tools to call, so a block that names one, and that no denial of
    /// its last turn stopped, is about its login.
    @Test func aBlockOnAServerThatNeedsALoginIsAboutTheLogin() {
        let login = "To log in to the MCP server github, run claude mcp login github in /work/digest, or run claude there and use /mcp."
        #expect(claudeBlock([[(clean, .denied)], [(readRepository, forbidden)]], on: "GitHub", summary: "Could not read the data.", servers: [("github", "needs-auth")])
            == .blocked(Block(reason: .permission, on: "GitHub", detail: "Could not read the data.", fix: login)))
        #expect(claudeBlock([[(clean, .denied)]], reason: "authentication", on: "GitHub", summary: "Could not read the data.", servers: [("github", "needs-auth")])
            == .blocked(Block(reason: .authentication, on: "GitHub", detail: "Could not read the data.", fix: login)))
    }

    @Test func aRuleThatTheJobHasIsNotNamedAgain() {
        let had = claudeBlock([[(touch, .denied)]], extraArgs: ["--allowedTools", "Bash(touch notes.txt)", "--max-turns", "3"])
        #expect(had == .blocked(Block(
            reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.",
            fix: "The job already allows Bash(touch notes.txt) with --allowedTools, so something outside the job's settings denied the call, such as a deny rule in Claude Code's settings."
        )))
        let partly = claudeBlock([[(touch, .denied), (StreamCall.bash("toolu_ls", "ls"), .denied)]], extraArgs: ["--allowed-tools=Bash(touch notes.txt)"])
        guard case .blocked(let block) = partly else { Issue.record("not blocked"); return }
        #expect(block.fix == allowing("'Bash(ls)'"))
    }

    /// jugi cleans a block's text before it prints it, so a rule that holds a character that cleaning removes or
    /// replaces would allow another command when pasted. The text then says in words what to add, and the form of a
    /// rule.
    @Test(arguments: ["printf '\u{1B}[31mred\u{1B}[0m' > notes.txt", "touch \u{202E}txt.exe", "touch del\u{7F}x", "touch c1\u{9B}x"])
    func aRuleThatJugiDoesNotPrintIsNamedInWords(command: String) {
        let form = "A shell command's rule is Bash(<command>) with its exact command, and another tool's rule is the tool's name."
        let words = "To allow it, add --allowedTools and the rule of the denied call to the job's extra arguments with jugi edit inbox-digest --add-extra-arg. \(form) jugi prints no command for this, because the rule holds a character that it does not print."
        #expect(claudeBlock([[(StreamCall.bash("toolu_odd", command), .denied)]])
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: words)), "\(command)")
        let two = "To allow it, add --allowedTools and the rules of the denied calls to the job's extra arguments with jugi edit inbox-digest --add-extra-arg. \(form) jugi prints no command for this, because a rule holds a character that it does not print."
        #expect(claudeBlock([[(touch, .denied), (StreamCall.bash("toolu_odd", command), .denied)]])
            == .blocked(Block(reason: .permission, on: "Claude Code permissions", detail: "The call needs approval.", fix: two)), "\(command)")
    }

    @Test func aCommandOfMoreThanOneLineGetsNoRuleButTheBlockStaysOnThePermissions() {
        #expect(claudeBlock([[(StreamCall.bash("toolu_commit", "git commit -F - <<'EOF'\nAdd notes\nEOF"), .denied)]]) == .blocked(Block(
            reason: .permission, on: "Claude Code permissions", detail: "The call needs approval."
        )))
    }

    /// A permission block without a denied call in the stream, such as a token without a scope, gets no text, and a
    /// block with another reason keeps its own name even when its last call was denied.
    @Test func aBlockThatTheRulesDidNotCauseKeepsItsNameAndGetsNoText() {
        #expect(claudeBlock([[(readRepository, forbidden)]], on: "GitHub API") == .blocked(Block(reason: .permission, on: "GitHub API", detail: "The call needs approval.")))
        #expect(claudeBlock([[(StreamCall.bash("toolu_cat", "cat ~/.config/gh/hosts.yml"), .denied)]], reason: "authentication", on: "GitHub CLI")
            == .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "The call needs approval.")))
    }

    @Test func codexTellsTheAgentAboutItsRulesAndClaudeCodeNeedsNothing() {
        #expect(codex.rulesInstruction(for: settings(.codex, permission: "read-only")) == codexSandboxInstruction)
        #expect(claude.rulesInstruction(for: settings(.claude, permission: "manual")) == nil)
        #expect(codex.rulesName == "Codex sandbox" && claude.rulesName == "Claude Code permissions")
    }
}
