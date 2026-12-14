import Foundation
import JugiCore
import JugiMenuCore
import Testing

@Test func theSnapshotJSONHasEveryKeyInAFixedOrder() throws {
    let blocked = try JobID("daily-report")
    let run = RunID("20261208T090000Z-s")!
    let snapshot = Snapshot(
        look: .attention,
        notice: Notice(kind: .off, title: "Automatic runs are off", lines: ["Jobs run only when you start them."], actionTitle: "Turn on"),
        rows: [
            Row(
                id: blocked, name: "Daily report", mark: .attention, line: "Blocked today 09:00 · Runs are on hold",
                block: BlockText(
                    headline: "GitHub CLI: login needed", explanation: "gh asked for \"gh auth login\".", fix: "Log in with gh auth login.", run: run
                ),
                newestRunNotSkipped: run, newestRunWithSession: run, actions: [.runNow, .openConversation, .copyCommand, .delete]
            ),
        ],
        problems: ["jobs/broken/job.json: It is not valid JSON."],
        emptyMessage: nil,
        terminals: Terminals(
            scriptRunners: [TerminalApp(id: iTermID, name: "iTerm2", url: iTermApp)], chosen: TerminalChoice.Kept(id: iTermID, name: "iTerm2"),
            handler: nil
        )
    )
    #expect(snapshot.json.serialized(expandedLevels: 0) == """
        {"look": "attention", \
        "notice": {"kind": "off", "title": "Automatic runs are off", "lines": ["Jobs run only when you start them."], "fix": null, \
        "actionTitle": "Turn on"}, \
        "rows": [{"id": "daily-report", "name": "Daily report", "mark": "attention", "line": "Blocked today 09:00 · Runs are on hold", \
        "lastRun": null, \
        "block": {"headline": "GitHub CLI: login needed", "explanation": "gh asked for \\"gh auth login\\".", \
        "fix": "Log in with gh auth login.", "command": null, \
        "commandIsCurrent": false, "run": "20261208T090000Z-s"}, \
        "newestRunNotSkipped": "20261208T090000Z-s", "newestRunWithSession": "20261208T090000Z-s", \
        "actions": ["Run now", "Open last conversation in iTerm2", "Copy command to open last conversation", "Delete…"]}], \
        "problems": ["jobs/broken/job.json: It is not valid JSON."], \
        "emptyMessage": null, \
        "terminals": {"offered": [{"name": "Terminal", "id": "com.apple.Terminal"}, {"name": "iTerm2", "id": "com.googlecode.iterm2"}], \
        "checked": "iTerm2", "opener": "iTerm2", "notice": null}}
        """)
}

@Test func anEmptySnapshotKeepsEveryKey() {
    let gone = Terminals(scriptRunners: [], chosen: TerminalChoice.Kept(id: iTermID, name: "iTerm2"), handler: nil)
    let snapshot = Snapshot(look: .normal, notice: nil, rows: [], problems: [], emptyMessage: "No jobs yet.", terminals: gone)
    #expect(snapshot.json.serialized(expandedLevels: 0) == """
        {"look": "normal", "notice": null, "rows": [], "problems": [], "emptyMessage": "No jobs yet.", \
        "terminals": {"offered": [{"name": "Terminal", "id": "com.apple.Terminal"}], "checked": "Same as macOS (Terminal)", \
        "opener": "Terminal", "notice": "iTerm2 is not on this Mac or does not say that it runs scripts, so conversations open in Terminal."}}
        """)
}
