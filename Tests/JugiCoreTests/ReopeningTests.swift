import Foundation
import Testing
@testable import JugiCore

struct ReopeningTests {
    private let claude = Agent.claude.adapter!

    @Test func theJobsEnvGoesOnTopOfTheTerminalsEnvironment() {
        var job = JobSettings(schedule: .hourly, cwd: "/work")
        job.env = ["CLAUDE_CONFIG_DIR": "/work/agent-config", "TOKEN": "from-the-job"]
        let terminal = ["HOME": "/home/someone", "TOKEN": "from-the-terminal", "TERM": "xterm-256color"]
        let reopening = Reopening(session: "session-1", of: claude, for: job, terminal: terminal)
        #expect(reopening.environment == [
            "HOME": "/home/someone", "TERM": "xterm-256color",
            "CLAUDE_CONFIG_DIR": "/work/agent-config", "TOKEN": "from-the-job",
        ])
        #expect(reopening.arguments == ["claude", "--resume", "session-1"])
        #expect(reopening.workingFolder == "/work")
        #expect(reopening.jobEnvNames == ["CLAUDE_CONFIG_DIR", "TOKEN"])
    }

    @Test func theAgentIsFoundOnThePathThatTheJobsEnvSets() throws {
        try withTemporaryFolder { folder in
            let terminalBin = folder.appending(component: "terminal-bin")
            let jobBin = folder.appending(component: "job-bin")
            for bin in [terminalBin, jobBin] {
                try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                try executable(shell: "exit 0", at: bin.appending(component: "claude"))
            }
            var job = JobSettings(schedule: .hourly, cwd: folder.path)
            let terminal = ["PATH": "\(terminalBin.path):/usr/bin:/bin"]
            #expect(Reopening(session: "s", of: claude, for: job, terminal: terminal).executable == terminalBin.appending(component: "claude").path)
            job.env = ["PATH": "\(jobBin.path):/usr/bin:/bin"]
            #expect(Reopening(session: "s", of: claude, for: job, terminal: terminal).executable == jobBin.appending(component: "claude").path)
            job.env = ["PATH": "/usr/bin:/bin"]
            #expect(Reopening(session: "s", of: claude, for: job, terminal: terminal).executable == nil)
        }
    }

    @Test func aPrintedCommandNamesTheJobsEnvAndShowsNoValue() {
        var job = JobSettings(schedule: .hourly, cwd: "/work")
        #expect(Reopening(session: "s", of: claude, for: job, terminal: [:]).printNotice == nil)
        job.env = ["GH_CONFIG_DIR": "/secret-folder-value", "API_TOKEN": "secret-token-value"]
        let notice = Reopening(session: "s", of: claude, for: job, terminal: [:]).printNotice ?? ""
        #expect(notice == "This command leaves out the variables that the job's env sets: API_TOKEN, GH_CONFIG_DIR. jugi open without --print sets them for the agent.")
        #expect(!notice.contains("secret"))
    }
}
