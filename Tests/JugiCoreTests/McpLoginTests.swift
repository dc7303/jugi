import Foundation
@testable import JugiCore
import Testing

private let claude = try! #require(Agent.claude.adapter)
private let jobID = try! JobID("inbox-digest")

/// A Claude Code run with `servers` needing a login, whose agent ran the shell commands `ran` in its last turn, each of
/// which failed, and then reported a block on `on`.
private func block(on: String, reason: String = "authentication", servers: [String], ran: [String] = []) -> Outcome {
    var settings = JobSettings(name: "Inbox digest", schedule: .hourly, cwd: "/work/digest")
    settings.permission = "manual"
    let turn = ran.enumerated().map { (StreamCall.bash("toolu_\($0.offset)", $0.element), CallEnding.failed("Exit code 1")) }
    let events = claudeStream(
        servers: servers.map { ($0, "needs-auth") } + [("files", "connected")], turns: turn.isEmpty ? [] : [turn],
        report: blockedReport(reason, on: on, summary: "It asked for a login.")
    )
    return claude.read(status: .code(0), events: events, stderr: Data(), job: jobID, settings: settings).outcome
}

/// Whether a block on `on` names `server`.
private func names(_ on: String, _ server: String) -> Bool {
    mcpServers([server], namedBy: on) == [server]
}

private let googleServers = ["claude.ai Gmail", "claude.ai Google Calendar", "claude.ai Google Drive"]

private func mcpLoginText(_ servers: [String]) -> String {
    let commands = servers.map { "claude mcp login " + ($0.contains(" ") ? "'\($0)'" : $0) }
    return "To log in to the MCP server\(servers.count == 1 ? "" : "s") \(listed(servers)), run \(listed(commands)) in /work/digest, or run claude there and use /mcp."
}

struct McpLoginTests {
    /// Real server names, and the names that an agent gives a block. A block is about a server when it names the server
    /// or a part of its name, and nothing that the server's name lacks: `GitHub CLI` names the command line tool, not
    /// the server `github`. A block that names two platforms is about each.
    @Test(arguments: [
        ("plugin:linear:linear", "Linear", true),
        ("plugin:linear:linear", "Linear MCP", true),
        ("plugin:linear:linear", "the linear MCP server", true),
        ("plugin:linear:linear", "plugin:linear:linear", true),
        ("claude.ai Gmail", "Gmail", true),
        ("claude.ai Gmail", "claude.ai Gmail", true),
        ("claude.ai Gmail", "Gmail API", false),
        ("claude.ai Google Calendar", "Calendar", true),
        ("claude.ai Google Calendar", "Google Calendar MCP", true),
        ("claude.ai Google Calendar", "Google Drive", false),
        ("plugin:notes:atlas", "Atlas MCP", true),
        ("plugin:linear:linear", "GitHub CLI", false),
        ("plugin:linear:linear", "unknown", false),
        ("claude.ai Gmail", "Claude AI", false),
        ("github", "GitHub", true),
        ("github", "GitHub MCP server", true),
        ("github", "GitHub CLI", false),
        ("github", "github.com API", false),
        ("github", "GitHub API", false),
        ("github", "GitLab", false),
        ("git", "git", true),
        ("git", "GitHub", false),
        ("plugin:linear:linear", "Linear and Gmail", true),
        ("claude.ai Gmail", "Linear and Gmail", true),
        ("claude.ai Gmail", "Linear, Gmail", true),
        ("claude.ai Gmail", "Linear/Gmail", true),
        ("claude.ai Gmail", "Linear & Gmail API", false),
        ("claude.ai Gmail", "Gmail and Linear", true),
        ("plugin:linear:linear", "Linear and GitHub CLI", true),
    ])
    func aServerIsMatchedByItsWords(server: String, on: String, matches: Bool) {
        #expect(names(on, server) == matches, "\(server) / \(on)")
    }

    /// Agents add words to a server's name that every name could have, such as "workspace", "account", "integration",
    /// or a possessive, and often add a note in parentheses that says that the server needs a login. A tool's name,
    /// such as `mcp__plugin_linear_linear__create_issue`, names the server between its `__`. The verifier's cases, from
    /// the reports of real runs on a Mac. "Google Workspace" names every server whose name has "Google", whatever its
    /// note says.
    @Test(arguments: [
        ("plugin:linear:linear", "Linear workspace", true),
        ("claude.ai Gmail", "Gmail account", true),
        ("plugin:linear:linear", "Linear MCP server (needs authentication)", true),
        ("plugin:linear:linear", "Linear's MCP server", true),
        ("plugin:linear:linear", "Linear’s MCP server", true),
        ("plugin:linear:linear", "The Linear integration", true),
        ("plugin:linear:linear", "mcp__plugin_linear_linear__create_issue", true),
        ("plugin:linear:linear", "Linear (mcp__plugin_linear_linear__list_issues)", true),
        ("github", "mcp__github__create_issue", true),
        ("github", "mcp__github__list__issues", true),
        ("plugin:linear:linear", "mcp__github__create_issue", false),
        ("claude.ai Gmail", "Google Workspace (Gmail, Calendar)", true),
        ("claude.ai Google Calendar", "Google Workspace (Gmail, Calendar)", true),
        ("claude.ai Google Drive", "Google Workspace (Gmail, Calendar)", true),
        ("github", "GitHub CLI", false),
        ("github", "GitHub CLI (gh)", false),
        ("github", "GitHub API", false),
        ("claude.ai Gmail", "Gmail API", false),
        ("claude.ai Gmail", "Gmail API (needs a token)", false),
    ])
    func aServerIsMatchedByTheWordsThatAgentsAdd(server: String, on: String, matches: Bool) {
        #expect(names(on, server) == matches, "\(server) / \(on)")
    }

    /// A platform's own words, outside its notes, name the server whatever the note says, such as that the server
    /// needs a login in words of the agent's own. The verifier's phrasings, which named no server when a note's words
    /// counted as the platform's.
    @Test(arguments: [
        "Linear (token expired)", "Linear (OAuth token expired)", "Linear (session expired)", "Linear (needs re-authentication)",
        "Linear (reauthentication required)", "Linear (authorization required)", "Linear (unauthorized)", "Linear (401 Unauthorized)",
        "Linear MCP (not connected)", "Linear (disconnected)", "Linear (status: needs-auth)", "Linear (log in required)",
        "Linear (must authenticate)", "Linear (credentials missing)", "Linear (signed out)", "Linear (no access token)",
        "Linear (authenticate in /mcp)", "Linear (requires user login)", "Linear (re-auth needed)", "Linear (authentication pending)",
        "Linear (needs login, token expired)", "Linear MCP server (needs authentication)", "Linear (not logged in)",
        "Linear MCP (needs-auth)", "Linear (OAuth login required)", "Linear needs login", "Linear MCP server not authenticated",
        "Linear: login required",
    ])
    func aPlatformsOwnWordsNameTheServerWhateverItsNoteSays(on: String) {
        #expect(block(on: on, servers: ["plugin:linear:linear"]) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: mcpLoginText(["plugin:linear:linear"])
        )), "\(on)")
    }

    /// A platform names no server when its note names a program that the agent ran in its last turn, by its name or its
    /// path, or says that the agent reached the platform another way, with a word such as CLI or API or with a URL, and
    /// nothing in its note does when its own words say so. A note that names a program that the agent did not run in
    /// its last turn does not change the server that the platform names, and neither does a program whose words every
    /// server's name may have, such as claude. The verifier's phrasings, beside the servers that need a login.
    @Test(arguments: [
        ("GitHub (gh CLI)", ["github"], [String](), [String]()),
        ("GitHub (CLI)", ["github"], [], []),
        ("gh CLI (GitHub)", ["github"], [], []),
        ("gh CLI (GitHub, git)", ["github"], [], []),
        ("GitHub (API)", ["github"], [], []),
        ("GitHub (gh CLI)", ["plugin:github:github"], [], []),
        ("gh CLI (GitHub)", ["plugin:github:github"], [], []),
        ("Google account (gcloud CLI)", googleServers, [], []),
        ("Gmail (API)", googleServers, [], []),
        ("Slack (webhook URL)", ["slack"], [], []),
        ("Linear (https://linear.app)", ["plugin:linear:linear"], [], []),
        ("Slack (curl https://hooks.slack.com/x)", ["slack"], [], []),
        ("GitHub (git push)", ["github"], ["git push origin main"], []),
        ("git push (GitHub)", ["github"], ["git push origin main"], []),
        ("git push (origin, GitHub)", ["github"], ["git push origin main"], []),
        ("GitHub account (gh not logged in)", ["github"], ["gh pr create --fill"], []),
        ("GitHub (gh auth login needed)", ["github"], ["gh auth status"], []),
        ("GitHub (gh)", ["github"], ["/opt/homebrew/bin/gh pr list"], []),
        ("Google (gcloud auth)", googleServers, ["gcloud auth print-access-token"], []),
        ("gcloud (Google account)", googleServers, ["gcloud auth list"], []),
        ("Google Drive (rclone)", googleServers, ["rclone ls gdrive:"], []),
        ("Linear (curl)", ["plugin:linear:linear"], ["cd /work/digest && curl -s https://api.linear.app/graphql"], []),
        ("Docker Hub (docker login)", ["docker"], ["docker push acme/app"], []),
        ("GitHub (git push)", ["github"], [], ["github"]),
        ("GitHub (git push)", ["github"], ["gh pr view 7"], ["github"]),
        ("Google Drive (rclone)", googleServers, ["gcloud auth list"], ["claude.ai Google Drive"]),
        ("Gmail (claude.ai connector)", googleServers, ["claude mcp list"], ["claude.ai Gmail"]),
    ])
    func aNoteNamesNoServerWhenItNamesAProgramThatTheAgentRanOrAnotherWay(on: String, servers: [String], ran: [String], about: [String]) {
        #expect(block(on: on, servers: servers, ran: ran) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: about.isEmpty ? nil : mcpLoginText(about)
        )), "\(on) after \(ran)")
    }

    /// Only its program names a command, so a platform that shares a word with the arguments of a command of the last
    /// turn still names its server, as after `which linear`, `gh auth status`, or the `in` of a `for` loop. The
    /// verifier's collisions, each of which lost its login while one-word arguments counted. A note that holds only an
    /// argument of the command that stopped the agent, as "GitHub (push access denied)" after `git push`, gets the login
    /// too, which changes nothing that stopped git: one login too many.
    @Test(arguments: [
        ("Linear (login required)", ["plugin:linear:linear"], ["which linear"], ["plugin:linear:linear"]),
        ("Linear MCP", ["plugin:linear:linear"], ["env | grep -i linear"], ["plugin:linear:linear"]),
        ("Linear (needs authentication)", ["plugin:linear:linear"], ["claude mcp list | grep -i linear"], ["plugin:linear:linear"]),
        ("Linear MCP (needs auth)", ["plugin:linear:linear"], ["echo Linear needs login"], ["plugin:linear:linear"]),
        ("Notion (auth expired)", ["claude.ai Notion"], ["grep -ri notion .mcp.json"], ["claude.ai Notion"]),
        ("Notion (auth expired)", ["claude.ai Notion"], ["gh auth status"], ["claude.ai Notion"]),
        ("Linear (not logged in)", ["plugin:linear:linear"], [#"for f in *.md; do wc -l "$f"; done"#], ["plugin:linear:linear"]),
        ("GitHub (push access denied)", ["github"], ["git push origin main"], ["github"]),
        ("GitHub push (access denied)", ["github"], ["git push origin main"], ["github"]),
        ("GitHub (needs auth)", ["github"], ["gh auth status"], ["github"]),
    ])
    func aPlatformThatSharesAWordWithTheArgumentsOfACommandStillNamesItsServer(on: String, servers: [String], ran: [String], about: [String]) {
        #expect(block(on: on, servers: servers, ran: ran) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: mcpLoginText(about)
        )), "\(on) after \(ran)")
    }

    /// The programs of the last turn are those that bash runs. A word in quotes, in a here-document, or in a comment, or
    /// in the list of a `for` loop, runs nothing, so it names no command, as in the message of a commit, and the
    /// program of a command substitution runs. A quote after a backslash starts no part in quotes, so the commands
    /// after it still count. See `ShellProgramsTests` for each form.
    @Test(arguments: [
        ("Linear (needs auth)", ["plugin:linear:linear"], [#"echo "done; linear sync" >> progress.md"#], ["plugin:linear:linear"]),
        ("Linear (needs authentication)", ["plugin:linear:linear"], ["git commit -m \"Add the weekly digest\n\nLinear issues are not synced\""], ["plugin:linear:linear"]),
        ("Linear (needs authentication)", ["plugin:linear:linear"], ["git commit -m \"$(cat <<'EOF'\nLinear issues are synced\nEOF\n)\""], ["plugin:linear:linear"]),
        ("Linear (needs authentication)", ["plugin:linear:linear"], ["cat > digest.md <<EOF\nLinear issues of the week\nEOF"], ["plugin:linear:linear"]),
        ("Linear (needs authentication)", ["plugin:linear:linear"], [#"cat > digest.md <<\EOF"# + "\nLinear issues of the week\nEOF"], ["plugin:linear:linear"]),
        ("Linear (needs authentication)", ["plugin:linear:linear"], ["npm test  # run first; linear sync runs later"], ["plugin:linear:linear"]),
        ("Linear (not logged in)", ["plugin:linear:linear"], ["for team in linear notion; do echo $team; done"], ["plugin:linear:linear"]),
        ("Linear (needs auth)", ["plugin:linear:linear"], [#"echo "$(linear whoami)""#], []),
        ("GitHub (gh)", ["github"], [#"echo it\'s down; gh auth status"#], []),
    ])
    func theProgramsOfTheLastTurnAreThoseThatBashRuns(on: String, servers: [String], ran: [String], about: [String]) {
        #expect(block(on: on, servers: servers, ran: ran) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: about.isEmpty ? nil : mcpLoginText(about)
        )), "\(on) after \(ran)")
    }

    /// Only the programs of the last turn count. The agent went on after an earlier turn, so a program that it ran
    /// there hides no server.
    @Test(arguments: [
        ([["linear sync"], ["git status"]], ["plugin:linear:linear"]),
        ([["git status"], ["linear sync"]], [String]()),
    ])
    func onlyTheProgramsOfTheLastTurnNameACommand(turns: [[String]], about: [String]) {
        var settings = JobSettings(name: "Inbox digest", schedule: .hourly, cwd: "/work/digest")
        settings.permission = "manual"
        let events = claudeStream(
            servers: [("plugin:linear:linear", "needs-auth")],
            turns: turns.enumerated().map { turn in
                turn.element.map { (StreamCall.bash("toolu_\(turn.offset)", $0), CallEnding.failed("Exit code 1")) }
            },
            report: blockedReport("authentication", on: "Linear (needs auth)", summary: "It asked for a login.")
        )
        #expect(claude.read(status: .code(0), events: events, stderr: Data(), job: jobID, settings: settings).outcome == .blocked(Block(
            reason: .authentication, on: "Linear (needs auth)", detail: "It asked for a login.", fix: about.isEmpty ? nil : mcpLoginText(about)
        )), "\(turns)")
    }

    /// A list in parentheses names platforms of its own, in any order, as a list outside them does, by the same rules,
    /// so an item still names its server when the note names a program that the agent ran. A list of command line tools
    /// or APIs names no server. "Google" names each server whose name has "Google" by itself.
    @Test(arguments: [
        ("Workspace (Gmail, Calendar)", googleServers, [String](), ["claude.ai Gmail", "claude.ai Google Calendar"]),
        ("Google Workspace (Gmail, Calendar)", googleServers, [], googleServers),
        ("Google Workspace (Calendar, Gmail)", googleServers, [], googleServers),
        ("Google (Gmail and Drive)", googleServers, [], googleServers),
        ("Google (gcloud, Gmail)", googleServers, ["gcloud auth list"], ["claude.ai Gmail"]),
        ("Linear (not logged in, OAuth expired)", ["plugin:linear:linear"], [], ["plugin:linear:linear"]),
        ("GitHub (gh CLI, API)", ["github"], [], []),
        ("GitHub (CLI/API)", ["github"], [], []),
        ("GitHub (account, gh CLI)", ["github"], [], []),
    ])
    func aListInParenthesesNamesPlatformsOfItsOwn(on: String, servers: [String], ran: [String], about: [String]) {
        #expect(block(on: on, servers: servers, ran: ran) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: about.isEmpty ? nil : mcpLoginText(about)
        )), "\(on)")
    }

    /// Platforms joined by "and", outside parentheses or with notes of their own, each name their server.
    @Test(arguments: ["Linear and Gmail (both need login)", "Linear (token expired) and Gmail (OAuth)", "Gmail and Linear MCP (not connected)"])
    func eachPlatformThatAndJoinsNamesItsServer(on: String) {
        #expect(block(on: on, servers: ["plugin:linear:linear", "claude.ai Gmail"]) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: mcpLoginText(["plugin:linear:linear", "claude.ai Gmail"])
        )), "\(on)")
    }

    /// A note ends at its closing parenthesis, so a platform after it is not part of the note: what the note says
    /// about the platform before it says nothing about the one after it, and the other way around.
    @Test(arguments: [
        ("Linear (token expired) and GitHub CLI", ["plugin:linear:linear"]),
        ("gh CLI (GitHub) and Linear", ["plugin:linear:linear"]),
        ("GitHub (API), Linear", ["plugin:linear:linear"]),
    ])
    func aClosingParenthesisEndsANote(on: String, about: [String]) {
        #expect(block(on: on, servers: ["github", "plugin:linear:linear"]) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: mcpLoginText(about)
        )), "\(on)")
    }

    /// A note still open at the end of the text, as in a name that was cut short, ends there and counts as any note: a
    /// list in it names its items, and a program that the agent ran, named in it, leaves the platform naming no server.
    @Test(arguments: [
        ("Workspace (Gmail, Calendar", googleServers, [String](), ["claude.ai Gmail", "claude.ai Google Calendar"]),
        ("Google Workspace (Gmail, Drive", googleServers, [], googleServers),
        ("GitHub (git push", ["github"], ["git push origin main"], []),
        ("Linear (via the API", ["plugin:linear:linear"], [], []),
    ])
    func aNoteStillOpenAtTheEndOfTheTextEndsThere(on: String, servers: [String], ran: [String], about: [String]) {
        #expect(block(on: on, servers: servers, ran: ran) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: about.isEmpty ? nil : mcpLoginText(about)
        )), "\(on)")
    }

    /// A platform names a server when, apart from words that every name may have, its own words are all words of the
    /// server's name or the server's are all among them: "GitHub account" names `github`, and "GitLab" and "Google
    /// Docs" name none.
    @Test(arguments: [
        ("GitHub", ["github"], ["github"]),
        ("GitHub account", ["github"], ["github"]),
        ("GitHub integration", ["plugin:github:github"], ["plugin:github:github"]),
        ("Gmail account", googleServers, ["claude.ai Gmail"]),
        ("Google Calendar account", googleServers, ["claude.ai Google Calendar"]),
        ("Slack workspace", ["slack"], ["slack"]),
        ("GitLab", ["github"], []),
        ("Google Docs", googleServers, []),
    ])
    func aPlatformNamesAServerByTheWordsTheyShare(on: String, servers: [String], about: [String]) {
        #expect(block(on: on, servers: servers) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: about.isEmpty ? nil : mcpLoginText(about)
        )), "\(on)")
    }

    @Test func aToolNameOrANoteInParenthesesGetsTheLogin() {
        for on in ["mcp__plugin_linear_linear__create_issue", "Linear MCP server (needs authentication)"] {
            #expect(block(on: on, servers: ["plugin:linear:linear", "github"]) == .blocked(Block(
                reason: .authentication, on: on, detail: "It asked for a login.", fix: mcpLoginText(["plugin:linear:linear"])
            )), "\(on)")
        }
    }

    /// The verifier's table: the servers of one stream, and the platform that the agent named. Before, a server
    /// matched when its words were all in the platform's, so `GitHub CLI` and `github.com API` got the login of
    /// `github`, and `Linear and Gmail` got both only because each server's words were in the whole name.
    @Test(arguments: [
        ("Linear", ["plugin:linear:linear"]),
        ("linear MCP server", ["plugin:linear:linear"]),
        ("Gmail", ["claude.ai Gmail"]),
        ("GitHub CLI", []),
        ("GitLab", []),
        ("git", ["git"]),
        ("GitHub", ["github"]),
        ("github.com API", []),
        ("Linear and Gmail", ["plugin:linear:linear", "claude.ai Gmail"]),
    ])
    func everyCaseOfTheVerifiersTable(on: String, servers: [String]) {
        let fix = servers.isEmpty ? nil : mcpLoginText(servers)
        #expect(block(on: on, servers: ["plugin:linear:linear", "claude.ai Gmail", "github", "git"]) == .blocked(Block(
            reason: .authentication, on: on, detail: "It asked for a login.", fix: fix
        )), "\(on)")
    }

    @Test func aBlockGetsTheLoginOfTheServersItIsAboutAndNoOthers() {
        #expect(block(on: "Gmail", servers: ["plugin:linear:linear", "claude.ai Gmail"]) == .blocked(Block(
            reason: .authentication, on: "Gmail", detail: "It asked for a login.",
            fix: "To log in to the MCP server claude.ai Gmail, run claude mcp login 'claude.ai Gmail' in /work/digest, or run claude there and use /mcp."
        )))
        #expect(block(on: "Google", servers: ["claude.ai Google Calendar", "claude.ai Google Drive"]) == .blocked(Block(
            reason: .authentication, on: "Google", detail: "It asked for a login.",
            fix: "To log in to the MCP servers claude.ai Google Calendar and claude.ai Google Drive, run claude mcp login 'claude.ai Google Calendar' and claude mcp login 'claude.ai Google Drive' in /work/digest, or run claude there and use /mcp."
        )))
        #expect(block(on: "GitHub CLI", servers: ["plugin:linear:linear"]) == .blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "It asked for a login.")))
    }

    /// jugi cleans a block's text before it prints it, so `claude mcp login` with a name that holds a character that
    /// cleaning removes or replaces would name another server. The text then names only /mcp, which needs no name.
    @Test(arguments: ["linear\u{7}", "linear\u{1B}[0m", "linear\u{202E}", "linear\r"])
    func aServerNameThatJugiDoesNotPrintGetsNoLoginCommand(server: String) {
        #expect(block(on: "Linear", servers: [server]) == .blocked(Block(
            reason: .authentication, on: "Linear", detail: "It asked for a login.",
            fix: "To log in to the MCP server \(server), run claude in /work/digest and use /mcp."
        )), "\(server.debugDescription)")
        #expect(block(on: "Linear and Gmail", servers: [server, "claude.ai Gmail"]) == .blocked(Block(
            reason: .authentication, on: "Linear and Gmail", detail: "It asked for a login.",
            fix: "To log in to the MCP servers \(server) and claude.ai Gmail, run claude in /work/digest and use /mcp."
        )), "\(server.debugDescription)")
    }

    /// zsh reads a word that starts with `=` as the path of the program it names, so `claude mcp login =ls` would pass
    /// /bin/ls. Such a name is in quotes.
    @Test func aServerNameThatStartsWithEqualsIsInQuotes() {
        #expect(block(on: "ls", servers: ["=ls"]) == .blocked(Block(
            reason: .authentication, on: "ls", detail: "It asked for a login.",
            fix: "To log in to the MCP server =ls, run claude mcp login '=ls' in /work/digest, or run claude there and use /mcp."
        )))
    }

    /// A call to a server's tool needs the server to be logged in, so a block whose last call Claude Code's rules denied
    /// gets the rule, not a login.
    @Test func aBlockOnClaudeCodesPermissionsKeepsItsOwnText() {
        var settings = JobSettings(name: "Inbox digest", schedule: .hourly, cwd: "/work/digest")
        settings.permission = "manual"
        let create = StreamCall(id: "toolu_create", tool: "mcp__plugin_linear_linear__create_issue", input: ["title": "Digest"])
        let events = claudeStream(
            servers: [("plugin:linear:linear", "connected"), ("claude.ai Gmail", "needs-auth")], turns: [[(create, .denied)]],
            report: blockedReport("permission", on: "Linear", summary: "Creating the issue needs approval.")
        )
        #expect(claude.read(status: .code(0), events: events, stderr: Data(), job: jobID, settings: settings).outcome == .blocked(Block(
            reason: .permission, on: "Claude Code permissions", detail: "Creating the issue needs approval.",
            fix: "To allow it, run jugi edit inbox-digest --add-extra-arg=--allowedTools --add-extra-arg=mcp__plugin_linear_linear__create_issue."
        )))
    }
}
