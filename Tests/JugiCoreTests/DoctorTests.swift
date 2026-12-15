import Foundation
@testable import JugiCore
import Testing

private let gitHubLogin = Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login")
private let claudeLogin = Block(reason: .authentication, on: "Claude Code", detail: "claude auth status --json says it is not logged in.")

private func wouldStart(_ shell: String = "/bin/zsh -l -i") -> DryRunReport {
    .wouldStart(CommandRecord(executable: "/opt/example/bin/claude", arguments: ["-p"], cwd: "/srv/work", jobEnvNames: [], shell: shell))
}

struct DoctorMachine {
    let machine: SchedulerMachine
    var answers: [String: DryRunReport] = [:]
    let asked = Asked()

    final class Asked {
        var ids: [String] = []
    }

    init(_ folder: URL) throws {
        machine = try SchedulerMachine(folder)
    }

    func add(_ id: String, change: (inout JobSettings) -> Void = { _ in }) throws {
        var settings = JobSettings(schedule: .hourly, cwd: machine.folder.path)
        change(&settings)
        _ = try machine.store.addJob(JobID(id), settings: settings, prompt: "Summarize yesterday.", now: utc("2026-12-08T09:00:00Z"), calendar: utcCalendar)
    }

    func doctor() -> DoctorReport {
        let (answers, asked) = (answers, asked)
        return Doctor(control: machine.control, calendar: utcCalendar) { id in
            asked.ids.append(id.rawValue)
            guard let answer = answers[id.rawValue] else { throw Failure("no dry run for \(id)") }
            return answer
        }.run()
    }
}

@Test func aHealthyMachinePassesEveryCheck() throws {
    try withTemporaryFolder { folder in
        var doctor = try DoctorMachine(folder)
        try doctor.add("daily-report")
        _ = try doctor.machine.control.turnOn(program: doctor.machine.program)
        doctor.answers = ["daily-report": wouldStart()]

        let report = doctor.doctor()

        #expect(report.scheduler.passed)
        #expect(report.environment == .read(modes: ["/bin/zsh -l -i"]))
        #expect(report.agents == [AgentCheck(agent: .claude, jobs: [try JobID("daily-report")], finding: .wouldStart(CommandRecord(
            executable: "/opt/example/bin/claude", arguments: ["-p"], cwd: "/srv/work", jobEnvNames: [], shell: "/bin/zsh -l -i"
        )))])
        #expect(report.jobs.isEmpty)
        #expect(report.exitCode == 0)
    }
}

/// A file that is not JSON, and one that this user cannot read.
@Test func eachJobThatCannotBeReadGetsOneFix() throws {
    try withTemporaryFolder { folder in
        let doctor = try DoctorMachine(folder)
        try doctor.add("not-json")
        try doctor.add("unreadable")
        let store = doctor.machine.store
        try write("not json", to: store.home.appending(path: "jobs/not-json/job.json"))
        let locked = store.home.appending(path: "jobs/unreadable/job.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path) }

        let problems = doctor.doctor().jobs.compactMap { job -> String? in
            if case .unreadable(_, let problem) = job { problem } else { nil }
        }

        #expect(problems.count == 2)
        #expect(problems.first?.hasSuffix("Fix the file by hand, or remove it.") == true)
        #expect(problems.last?.hasPrefix(locked.path) == true)
        #expect(problems.last?.hasSuffix(" Fix or remove that file.") == true)
        for problem in problems {
            #expect(problem.components(separatedBy: "Fix ").count == 2, "one fix in: \(problem)")
        }
    }
}

/// A jobs folder that cannot be listed fails the jobs line with a fix that works when followed: one that this user
/// cannot read, and a file in its place.
@Test(arguments: ["unreadable", "a file"])
func doctorGivesTheFixForAJobsFolderThatCannotBeListed(jobsFolder: String) throws {
    try withTemporaryFolder { folder in
        let doctor = try DoctorMachine(folder)
        try doctor.add("daily")
        let files = FileManager.default
        let jobs = doctor.machine.store.home.appending(component: "jobs")
        if jobsFolder == "a file" {
            try files.removeItem(at: jobs)
            try write("not a folder", to: jobs)
        } else {
            try files.setAttributes([.posixPermissions: 0o300], ofItemAtPath: jobs.path)
        }
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: jobs.path) }
        func listingProblems() -> [String] {
            doctor.doctor().jobs.compactMap { job -> String? in if case .unreadable(nil, let problem) = job { problem } else { nil } }
        }

        let problems = listingProblems()

        let fix = jobsFolder == "a file"
            ? "Move \(jobs.path) away, and jugi add creates the folder."
            : "Make \(jobs.path) a folder that you can read, such as with chmod u+rwx \(jobs.path)."
        #expect(problems.count == 1)
        #expect(problems.first?.hasSuffix(". " + fix) == true, "\(problems)")
        if jobsFolder == "a file" {
            try files.moveItem(at: jobs, to: folder.appending(component: "moved away"))
        } else {
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: jobs.path)
        }
        #expect(listingProblems().isEmpty)
    }
}

/// A runs folder that is not writable, a file in its place, and a missing one below a runs folder that is not writable.
@Test func doctorFailsAJobWhoseRunFoldersCannotBeCreatedAndNamesTheFolderAndTheFix() throws {
    try withTemporaryFolder { folder in
        let doctor = try DoctorMachine(folder)
        for id in ["file", "fine", "locked"] { try doctor.add(id) }
        let runs = doctor.machine.store.home.appending(component: "runs")
        let locked = runs.appending(component: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try write("not a folder", to: runs.appending(component: "file"))
        func setMode(_ mode: Int, of url: URL) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        try setMode(0o555, of: locked)
        defer { for url in [runs, locked] { try? setMode(0o700, of: url) } }
        func cannotCreate(_ id: String, in folder: URL, _ problem: String) throws -> JobAttention {
            .cannotCreateRuns(try JobID(id), folder: folder.path, problem: "No run of \(id) can start, because \(problem)")
        }
        let file = try cannotCreate("file", in: runs.appending(component: "file"), "\(runs.path)/file is not a folder. Move it away, and the next run creates the folder.")

        #expect(doctor.doctor().jobs == [
            file,
            try cannotCreate("locked", in: locked, "jugi cannot create its run folders in \(locked.path): Permission denied. Fix it with chmod u+rwx \(locked.path)."),
        ])

        try setMode(0o555, of: runs)
        #expect(doctor.doctor().jobs.dropFirst().first == (try cannotCreate(
            "fine", in: runs, "jugi cannot create its run folders in \(runs.path): Permission denied. Fix it with chmod u+rwx \(runs.path)."
        )), "a job without a runs folder needs a runs folder that can be written")
        #expect(doctor.doctor().exitCode == 1)
    }
}

/// A link at the job's runs folder, at the runs folder, or at the lock file keeps every run of the job from starting,
/// wherever it leads, because a run creates nothing behind a link below the home. So does a runs folder that cannot be
/// searched or that is a file. The fix for a link at a runs folder pauses the jobs whose runs it holds until it is
/// gone, and moves the folder that it leads to back when there is one.
@Test func doctorFailsAJobWithALinkOnTheWayToItsRunsOrARunsFolderThatCannotBeUsed() throws {
    try withTemporaryFolder { folder in
        let folder = physical(folder)
        let doctor = try DoctorMachine(folder)
        let ids = ["dangling", "linked", "locked", "loop"]
        for id in ids { try doctor.add(id) }
        let files = FileManager.default
        let runs = doctor.machine.store.home.appending(component: "runs")
        let elsewhere = folder.appending(component: "elsewhere")
        let missing = folder.appending(path: "missing/runs").path
        try files.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try files.createDirectory(at: runs.appending(component: "locked"), withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: runs.path + "/dangling", withDestinationPath: missing)
        try files.createSymbolicLink(atPath: runs.path + "/linked", withDestinationPath: elsewhere.path)
        try files.createSymbolicLink(atPath: runs.path + "/loop", withDestinationPath: "loop")
        try files.createSymbolicLink(atPath: runs.path + "/locked/.lock", withDestinationPath: missing)
        func link(_ id: String, at path: String, pausing paused: String? = nil, leadsTo target: String? = nil) throws -> JobAttention {
            let paused = paused ?? id
            let move = target.map { " To keep the runs that it leads to, put their folder in its place with mv \($0) \(path)." } ?? ""
            let putBack = "\(target == nil ? "The link leads to no folder. " : "")Run jugi pause \(paused) first, then delete the link with rm \(path).\(move) Then run jugi resume \(paused). To keep the runs on another disk, link the whole jugi home instead."
            let fix = path.hasSuffix("/.lock") ? "Delete the link with rm \(path)." : putBack
            return .cannotCreateRuns(try JobID(id), folder: path, problem: "No run of \(id) can start, because \(path) is a symbolic link, and jugi run creates nothing behind one. \(fix)")
        }

        #expect(doctor.doctor().jobs == [
            try link("dangling", at: runs.path + "/dangling"),
            try link("linked", at: runs.path + "/linked", leadsTo: elsewhere.path),
            try link("locked", at: runs.path + "/locked/.lock"),
            try link("loop", at: runs.path + "/loop"),
        ])

        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: runs.path)
        let unsearchable = doctor.doctor().jobs
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runs.path)
        #expect(unsearchable == (try ids.map {
            .cannotCreateRuns(try JobID($0), folder: runs.path, problem: "No run of \($0) can start, because jugi cannot create its run folders in \(runs.path): Permission denied. Fix it with chmod u+rwx \(runs.path).")
        }))

        try files.removeItem(at: runs)
        try files.createSymbolicLink(atPath: runs.path, withDestinationPath: elsewhere.path)
        #expect(doctor.doctor().jobs == (try ids.map { try link($0, at: runs.path, pausing: ids.joined(separator: " "), leadsTo: elsewhere.path) }))

        try files.removeItem(at: runs)
        try write("not a folder", to: runs)
        #expect(doctor.doctor().jobs == (try ids.map {
            .cannotCreateRuns(try JobID($0), folder: runs.path, problem: "No run of \($0) can start, because \(runs.path) is not a folder. Move it away, and the next run creates the folder.")
        }))
    }
}

@Test func doctorReportsEachFailingCheckAndExitsOne() throws {
    try withTemporaryFolder { folder in
        var doctor = try DoctorMachine(folder)
        let machine = doctor.machine
        for id in ["alpha", "attention", "beta"] { try doctor.add(id) }
        try doctor.add("gamma") { $0.env = ["GH_CONFIG_DIR": "/srv/empty-gh"] }
        try doctor.add("paused")
        _ = try machine.store.pauseJob(JobID("paused"), now: utc("2026-12-08T09:00:00Z"))
        try doctor.add("broken")
        let brokenFile = machine.store.home.appending(path: "jobs/broken/job.json")
        try write("not json", to: brokenFile)
        let blockedRun = Run(
            id: RunID("20261208T093000Z-k3v9")!, jobID: try JobID("attention"), trigger: .manual, startedAt: utc("2026-12-08T09:30:00Z"),
            ending: Run.Ending(at: utc("2026-12-08T09:31:00Z"), outcome: .blocked(gitHubLogin)), agent: .claude
        )
        _ = try machine.store.claimRun(blockedRun.id, of: blockedRun.jobID)
        try machine.store.saveRun(blockedRun)
        _ = try machine.control.turnOn(program: machine.program)
        try FileManager.default.removeItem(atPath: machine.program)
        machine.launchd.loaded = [:]
        let shellFailure = "jugi could not read the environment of your login shell: /bin/zsh -l -i did not finish within 20 seconds."
        doctor.answers = ["alpha": .wouldEnd(.blocked(claudeLogin)), "gamma": .wouldEnd(.failed(exitCode: nil, message: shellFailure))]

        let report = doctor.doctor()

        #expect(!report.scheduler.passed)
        #expect(report.scheduler.health == .broken([.programMissing(path: machine.program), .notLoaded]))
        #expect(report.environment == .failed(shellFailure))
        #expect(try report.agents.map(\.jobs) == [["alpha", "attention", "beta"], ["gamma"]].map { try $0.map(JobID.init) })
        #expect(report.agents.map(\.finding) == [.wouldEnd(.blocked(claudeLogin)), .wouldEnd(.failed(exitCode: nil, message: shellFailure))])
        #expect(doctor.asked.ids == ["alpha", "gamma"], "one dry run for each agent and env, none for a paused job")
        #expect(report.jobs.count == 2)
        #expect(try report.jobs.first == .needsAttention(JobID("attention"), runID: blockedRun.id, block: gitHubLogin, endedAt: utc("2026-12-08T09:31:00Z")))
        guard case .unreadable(let id, let problem)? = report.jobs.last else {
            Issue.record("expected the unreadable job last, got \(report.jobs)")
            return
        }
        #expect(id == (try JobID("broken")))
        #expect(problem.contains(brokenFile.path))
        #expect(report.exitCode == 1)
    }
}

/// A run of a paused job, such as one that a person started by hand, that ends blocked after the pause makes the job
/// need attention as it does for an enabled job. The job stays paused, so it gets no dry run.
@Test func aPausedJobWhoseRunEndedBlockedAfterThePauseNeedsAttention() throws {
    try withTemporaryFolder { folder in
        let doctor = try DoctorMachine(folder)
        let store = doctor.machine.store
        let id = try JobID("paused")
        try doctor.add("paused")
        _ = try store.pauseJob(id, now: utc("2026-12-08T09:20:00Z"))
        let blocked = Run(
            id: RunID("20261208T093000Z-k3v9")!, jobID: id, trigger: .manual, startedAt: utc("2026-12-08T09:30:00Z"),
            ending: Run.Ending(at: utc("2026-12-08T09:31:00Z"), outcome: .blocked(gitHubLogin)), agent: .claude
        )
        _ = try store.claimRun(blocked.id, of: id)
        try store.saveRun(blocked)

        let report = doctor.doctor()

        #expect(report.jobs == [.needsAttention(id, runID: blocked.id, block: gitHubLogin, endedAt: utc("2026-12-08T09:31:00Z"))])
        #expect(doctor.asked.ids.isEmpty)
        #expect(report.exitCode == 1)
    }
}

@Test func eachCheckAloneFailsTheDoctor() throws {
    try withTemporaryFolder { folder in
        var doctor = try DoctorMachine(folder)
        try doctor.add("daily-report")
        _ = try doctor.machine.control.turnOn(program: doctor.machine.program)
        doctor.answers = ["daily-report": wouldStart()]
        #expect(doctor.doctor().exitCode == 0)

        doctor.machine.launchd.lastEnd = .exited(1)
        #expect(doctor.doctor().exitCode == 1, "the last tick exited with 1")
        doctor.machine.launchd.lastEnd = .exited(0)

        doctor.answers = ["daily-report": .wouldEnd(.failed(exitCode: nil, message: "claude is not on the PATH of your login shell."))]
        let report = doctor.doctor()
        #expect(report.environment == .read(modes: []), "the shell was read before the agent was looked for")
        #expect(report.exitCode == 1)

        doctor.answers = [:]
        let unchecked = doctor.doctor()
        #expect(unchecked.agents.map(\.finding) == [.dryRunFailed("no dry run for daily-report")])
        #expect(unchecked.environment == .notChecked, "no dry run got as far as the shell")
        #expect(unchecked.exitCode == 1)
    }
}

@Test func withNoEnabledJobTheRunChecksAreNotRun() throws {
    try withTemporaryFolder { folder in
        let doctor = try DoctorMachine(folder)
        _ = try doctor.machine.control.turnOn(program: doctor.machine.program)
        let report = doctor.doctor()
        #expect(report.environment == .notChecked)
        #expect(report.agents.isEmpty)
        #expect(doctor.asked.ids.isEmpty)
        #expect(report.exitCode == 0)
    }
}

@Test func aShellThatCannotBeReadFailsTheEnvironmentCheckThroughTheRealDryRun() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, shell: "exit 1")
        let runner = try fixture.runner()
        let machine = try SchedulerMachine(folder.appending(component: "machine"))
        let control = SchedulerControl(store: fixture.store, userHome: machine.userHome, launchctl: machine.launchd, clock: { RunFixture.clock }, sleep: { _ in })
        let report = Doctor(control: control, calendar: utcCalendar) { try runner.dryRun($0, trigger: .manual) }.run()
        guard case .failed(let message) = report.environment else {
            Issue.record("expected the environment check to fail, got \(report.environment)")
            return
        }
        #expect(message.hasPrefix("jugi could not read the environment of your login shell"))
        #expect(!fixture.agentStarted)
    }
}

/// The doctor reports a block with its fix: the block that a dry run of a logged-out agent would end on, and the block
/// of the job whose last run that login stopped.
@Test func theDoctorReportsTheFixOfTheBlockOfADryRunAndOfAJobThatNeedsAttention() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: Fake.loggedOut)
        let runner = try fixture.runner()
        guard case .recorded(let run) = try runner.run(fixture.id, trigger: .manual) else {
            Issue.record("expected a recorded run")
            return
        }
        let machine = try SchedulerMachine(folder.appending(component: "machine"))
        let control = SchedulerControl(store: fixture.store, userHome: machine.userHome, launchctl: machine.launchd, clock: { RunFixture.clock }, sleep: { _ in })
        let report = Doctor(control: control, calendar: utcCalendar) { try runner.dryRun($0, trigger: .manual) }.run()

        let fix = "Log in with claude auth login, or run claude and use /login."
        let block = Block(reason: .authentication, on: "Claude Code", detail: "claude auth status --json says it is not logged in.", fix: fix)
        #expect(report.agents == [AgentCheck(agent: .claude, jobs: [fixture.id], finding: .wouldEnd(.blocked(block)))])
        #expect(report.jobs.map { $0.json.serialized(expandedLevels: 0) } == [
            #"{"kind": "needsAttention", "id": "daily-report", "runId": "\#(run.id.rawValue)", "endedAt": "2026-12-08T10:00:30Z", "reason": "authentication", "on": "Claude Code", "detail": "claude auth status --json says it is not logged in.", "fix": "\#(fix)"}"#,
        ])
    }
}

/// A command job has no agent login, so the real dry run of one passes while the agent is logged out.
@Test func aCommandJobPassesTheDoctorWhileTheAgentIsLoggedOut() throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder, login: Fake.loggedOut)
        let command = try JobID("cost-report")
        var settings = JobSettings(schedule: .hourly, cwd: fixture.work.path)
        settings.agent = .command
        _ = try fixture.store.addJob(command, settings: settings, prompt: "./report.sh", now: RunFixture.addedAt, calendar: utcCalendar)
        let runner = try fixture.runner()
        let machine = try SchedulerMachine(folder.appending(component: "machine"))
        let control = SchedulerControl(store: fixture.store, userHome: machine.userHome, launchctl: machine.launchd, clock: { RunFixture.clock }, sleep: { _ in })
        let report = Doctor(control: control, calendar: utcCalendar) { try runner.dryRun($0, trigger: .manual) }.run()

        let shell = "\(fixture.shell.path) -l -i"
        let record = CommandRecord(executable: "/bin/sh", arguments: ["-c", "./report.sh"], cwd: fixture.work.path, jobEnvNames: [], shell: shell)
        #expect(report.agents.first { $0.agent == .command } == AgentCheck(agent: .command, jobs: [command], finding: .wouldStart(record)))
        guard case .wouldEnd(.blocked)? = report.agents.first(where: { $0.agent == .claude })?.finding else {
            Issue.record("expected the claude job's dry run to be blocked, got \(report.agents)")
            return
        }
        #expect(report.environment == .read(modes: [shell]))
    }
}

@Test func aDoctorReportPrintsAsJSONWithEveryKeyAlwaysPresent() throws {
    let report = DoctorReport(
        scheduler: SchedulerCheck(
            label: "io.github.dc7303.jugi.tick", file: "/srv/user/Library/LaunchAgents/io.github.dc7303.jugi.tick.plist",
            health: .broken([.programMissing(path: "/opt/example/bin/jugi"), .heartbeatStale(last: nil), .notLoaded]),
            launchd: .notLoaded, program: "/opt/example/bin/jugi", heartbeat: nil
        ),
        environment: .read(modes: ["/bin/zsh -l -i"]),
        agents: [
            AgentCheck(agent: .claude, jobs: [try JobID("daily-report"), try JobID("weekly-sync")], finding: wouldStart().agentFinding),
            AgentCheck(agent: .claude, jobs: [try JobID("gamma")], finding: .wouldEnd(.blocked(claudeLogin))),
            AgentCheck(agent: .codex, jobs: [try JobID("delta")], finding: .dryRunFailed("delta: prompt.md cannot be read.")),
        ],
        jobs: [
            .needsAttention(try JobID("attention"), runID: RunID("20261208T093000Z-k3v9")!, block: gitHubLogin, endedAt: utc("2026-12-08T09:31:00Z")),
            .unreadable(try JobID("broken"), problem: "broken: job.json is not JSON."),
            .unreadable(nil, problem: "jobs cannot be listed."),
        ]
    )
    #expect(report.json.serialized(expandedLevels: 2) == #"""
        {
          "passed": false,
          "scheduler": {
            "passed": false,
            "label": "io.github.dc7303.jugi.tick",
            "file": "/srv/user/Library/LaunchAgents/io.github.dc7303.jugi.tick.plist",
            "health": "broken",
            "faults": [{"kind": "programMissing", "path": "/opt/example/bin/jugi"}, {"kind": "heartbeatStale", "last": null}, {"kind": "notLoaded"}],
            "launchd": {"kind": "notLoaded"},
            "program": "/opt/example/bin/jugi",
            "heartbeat": null
          },
          "environment": {
            "passed": true,
            "kind": "read",
            "modes": ["/bin/zsh -l -i"],
            "problem": null
          },
          "agents": [
            {"passed": true, "agent": "claude", "jobs": ["daily-report", "weekly-sync"], "finding": {"kind": "wouldStart", "command": {"schemaVersion": 1, "executable": "/opt/example/bin/claude", "arguments": ["-p"], "cwd": "/srv/work", "jobEnv": [], "shell": "/bin/zsh -l -i"}}},
            {"passed": false, "agent": "claude", "jobs": ["gamma"], "finding": {"kind": "wouldEnd", "outcome": {"kind": "blocked", "reason": "authentication", "on": "Claude Code", "detail": "claude auth status --json says it is not logged in.", "fix": null}}},
            {"passed": false, "agent": "codex", "jobs": ["delta"], "finding": {"kind": "dryRunFailed", "problem": "delta: prompt.md cannot be read."}}
          ],
          "jobs": [
            {"kind": "needsAttention", "id": "attention", "runId": "20261208T093000Z-k3v9", "endedAt": "2026-12-08T09:31:00Z", "reason": "authentication", "on": "GitHub CLI", "detail": "gh asked for gh auth login", "fix": null},
            {"kind": "unreadable", "id": "broken", "problem": "broken: job.json is not JSON."},
            {"kind": "unreadable", "id": null, "problem": "jobs cannot be listed."}
          ]
        }
        """#)
}

extension DryRunReport {
    var agentFinding: AgentCheck.Finding {
        switch self {
        case .wouldStart(let record): .wouldStart(record)
        case .wouldEnd(let outcome): .wouldEnd(outcome)
        case .notStarted(let reason): .dryRunFailed("\(reason)")
        }
    }
}
