import Foundation
@testable import JugiCore
import Testing

// The claims of the fire times that ran lie in the runs folders, so a symbolic link at runs/ or runs/<job-id>/ takes
// them out of the home when a person deletes it. A person who follows the fix that jugi prints for such a link, with a
// tick between each pair of steps, must never see a fire time that ran start again.

private let fire = utc("2026-12-08T10:00:00Z")

struct LinkStory: Sendable, CustomTestStringConvertible {
    var linked = "runs/daily-report"
    /// The command whose fix the person follows: jugi run, jugi doctor, or jugi rm.
    var fixFrom = "jugi run"
    /// Jobs besides daily-report, all of which ran their latest fire time behind the link.
    var others: [String] = []
    /// Jobs that the person paused before the link stopped the runs.
    var paused: [String] = []
    var relative = false
    /// The folder that the link leads to is gone, as on a disk that is not mounted.
    var leadsNowhere = false
    /// Whether the person moves the folder back when the fix says how.
    var moves = true

    var testDescription: String {
        let jobs = (others.isEmpty ? "one job" : "\(others.count + 1) jobs") + (paused.isEmpty ? "" : ", \(paused.joined(separator: " and ")) paused")
        let move = leadsNowhere ? ", which leads nowhere" : fixFrom == "jugi rm" ? "" : moves ? ", with the move" : ", without the move"
        return "\(relative ? "a relative link" : "a link") at \(linked) with \(jobs), the fix from \(fixFrom)\(move)"
    }
}

let linkStories = [
    LinkStory(),
    LinkStory(fixFrom: "jugi doctor", moves: false),
    LinkStory(linked: "runs", others: ["weekly-digest"], relative: true),
    LinkStory(linked: "runs", fixFrom: "jugi doctor", others: ["weekly-digest"], paused: ["weekly-digest"]),
    LinkStory(linked: "runs", others: ["weekly-digest"], paused: ["weekly-digest"], moves: false),
    LinkStory(fixFrom: "jugi doctor", leadsNowhere: true),
    LinkStory(paused: ["daily-report"]),
    LinkStory(fixFrom: "jugi rm"),
]

@Test(arguments: linkStories)
func followingTheFixForALinkAtTheRunsFoldersStartsNoFireTimeThatRanAgain(_ story: LinkStory) throws {
    try withTemporaryFolder { folder in
        let fixture = try RunFixture(in: folder)
        let store = fixture.store
        let ids = try [fixture.id] + story.others.map(JobID.init)
        for id in ids.dropFirst() {
            _ = try store.addJob(id, settings: JobSettings(schedule: .hourly, cwd: fixture.work.path), prompt: "Report.", now: RunFixture.addedAt, calendar: utcCalendar)
        }
        for id in ids {
            let run = Run(
                id: .scheduled(for: fire), jobID: id, trigger: .scheduled(for: fire), startedAt: fire,
                ending: Run.Ending(at: fire.addingTimeInterval(20), outcome: .succeeded(summary: "Done.")), agent: .claude
            )
            #expect(try store.claimRun(run.id, of: id) == .claimed)
            try store.saveRun(run)
        }
        for id in story.paused { _ = try store.pauseJob(JobID(id), now: RunFixture.clock) }
        let link = store.home.appending(path: story.linked)
        let target = folder.appending(path: "other-disk/runs-elsewhere")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: link, to: target)
        let up = String(repeating: "../", count: story.linked.split(separator: "/").count)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: story.relative ? up + "other-disk/runs-elsewhere" : target.path)
        if story.leadsNowhere { try FileManager.default.moveItem(at: target, to: folder.appending(component: "not-mounted")) }

        let text = try fixText(from: story.fixFrom, fixture)
        let steps = try printedCommands(in: text)
        let move = steps.first { $0.first == "mv" }
        #expect(text.contains("The link leads to no folder.") == story.leadsNowhere)
        #expect((move != nil) == (!story.leadsNowhere && story.fixFrom != "jugi rm"), "the fix moves the folder back only when the link leads to one")

        // A tick right after each step, and one two hours later for a person who takes that long. No job behind the link
        // may start between two steps, and after the last one only a fire time that has not run may start.
        let behind = story.linked == "runs" ? ids : [fixture.id]
        let taken = steps.filter { $0.first != "mv" || story.moves }
        for (index, step) in taken.enumerated() {
            try perform(step, in: store)
            for time in [RunFixture.clock, RunFixture.clock.addingTimeInterval(2 * 3600)] {
                let tick = Tick(store: store, now: time, calendar: utcCalendar, program: "/opt/example/bin/jugi", environment: [:]) { _ in 0 }
                for job in tick.plan().jobs where behind.contains(job.id) {
                    guard case .due(let due)? = job.decision else { continue }
                    #expect(index == taken.count - 1 && due != fire, "after \(step.joined(separator: " ")), a tick at \(time) starts \(job.id) for \(due)")
                }
            }
            for id in story.paused { #expect(try store.loadJob(JobID(id)).enabled == false, "\(id) stays paused") }
        }

        let kept = story.fixFrom == "jugi rm" ? [] : ids
        #expect(try kept.allSatisfy { try store.loadJob($0).enabled == !story.paused.contains($0.rawValue) })
        if move != nil, story.moves {
            #expect(try kept.allSatisfy { try store.runIDs(of: $0) == [.scheduled(for: fire)] }, "the runs are back")
        }
        #expect(store.jobChecks(now: RunFixture.clock, calendar: utcCalendar).attention == [], "jugi doctor finds no job to fix")
    }
}

/// What jugi run, jugi doctor, or jugi rm says to do about the link.
private func fixText(from command: String, _ fixture: RunFixture) throws -> String {
    switch command {
    case "jugi doctor":
        guard case .cannotCreateRuns(_, _, let problem)? = fixture.store.jobChecks(now: RunFixture.clock, calendar: utcCalendar).attention.first else {
            throw Failure("jugi doctor finds no link")
        }
        return problem
    case "jugi rm":
        return try errorText { try fixture.store.removeJob(fixture.id) }
    default:
        return try errorText { _ = try fixture.runner().run(fixture.id, trigger: .manual) }
    }
}

/// Does in `store` what a person who pastes `words` does: jugi pause, jugi resume, and jugi rm change the store as the
/// commands do, and rm and mv run.
private func perform(_ words: [String], in store: Store) throws {
    switch (words[0], words.dropFirst().first) {
    case ("jugi", "pause"): for id in words.dropFirst(2) { _ = try store.pauseJob(JobID(id), now: RunFixture.clock) }
    case ("jugi", "resume"): for id in words.dropFirst(2) { _ = try store.resumeJob(JobID(id), now: RunFixture.clock) }
    case ("jugi", "rm"): try store.removeJob(JobID(words[2]))
    case ("rm", _), ("mv", _):
        let process = try Process.run(URL(fileURLWithPath: "/bin/" + words[0]), arguments: Array(words.dropFirst()))
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("\(words) exited with \(process.terminationStatus)") }
    default:
        throw Failure("no person knows what \(words) does")
    }
}
