import Foundation
@testable import JugiCore
import JugiMenuCore
import Testing

private let newYork = calendar("America/New_York")
private let now = utc("2026-12-09T15:00:00Z")
private let runID = RunID("20261209T143000Z-s")!
private let gitHubLogin = Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login.")

private func job(_ id: String) -> JobID {
    try! JobID(id)
}

private func heading(_ id: String, _ jobs: String...) -> Heading {
    Heading(id: HeadingID(id)!, name: id.uppercased(), jobs: jobs.map(job))
}

private func arrangement(_ loose: String..., headings: [Heading] = []) -> Arrangement {
    Arrangement(loose: loose.map(job), headings: headings)
}

private func entry(_ id: String, _ status: JobStatus = idle(at: 11), under heading: String? = nil) -> JobEntry {
    let settings = JobSettings(name: id, schedule: .hourly, cwd: "/tmp")
    let job = Job(id: job(id), enabled: true, armedAt: utc("2026-12-01T00:00:00Z"), settings: settings)
    return JobEntry(
        job: job, status: status, newestRunNotSkipped: nil, newestRunWithSession: nil, requestedHeading: heading.flatMap(HeadingID.init)
    )
}

private func idle(at hour: Int) -> JobStatus {
    .idle(last: nil, nextFire: utc("2026-12-09T\(hour):00:00Z"))
}

private let running = JobStatus.running(Run(id: runID, jobID: job("job"), trigger: .manual, startedAt: now, agent: .claude))
private let paused = JobStatus.paused(last: nil)
private let attention = JobStatus.needsAttention(runID: runID, block: gitHubLogin, endedAt: now)

private func snapshot(_ entries: [JobEntry], _ arrangement: Arrangement = Arrangement(), problems: [String] = [], unreadable: String? = nil) -> Snapshot {
    makeSnapshot(
        MenuState(entries: entries, problems: problems, scheduler: nil, terminals: terminalOnly), now: now, calendar: newYork,
        kept: Arrangement.Kept(arrangement, problem: unreadable)
    )
}

extension Snapshot {
    fileprivate var ids: [String] { rows.map(\.id.rawValue) }
    /// The headings as the panel shows them, each with the ids of its rows.
    fileprivate var shownGroups: [String] { groups.map { "\($0.name): \($0.rows.map(\.id.rawValue).joined(separator: " "))" } }
}

@Test func withNothingArrangedAJobThatNeedsAttentionIsAtTheTopAndTheRestFollowInTheAutomaticOrder() {
    let shown = snapshot([entry("d", paused), entry("c", idle(at: 12)), entry("b", attention), entry("a", running)])
    #expect(shown.pinned.map(\.id.rawValue) == ["b"])
    #expect(shown.loose.map(\.id.rawValue) == ["a", "c", "d"])
    #expect(shown.groups.isEmpty)
    #expect(shown.ids == ["b", "a", "c", "d"])
}

@Test func theOrderStaysWhenStatusesAndNextRunsChange() {
    let arranged = arrangement("c", headings: [heading("sre", "a", "b")])
    let before = snapshot([entry("a", running), entry("b", paused), entry("c", idle(at: 12))], arranged)
    let after = snapshot([entry("a", idle(at: 20)), entry("b", running), entry("c", paused)], arranged)
    #expect(before.ids == ["c", "a", "b"])
    #expect(after.ids == ["c", "a", "b"])
    #expect(after.shownGroups == ["SRE: a b"])
    #expect(after.rows.map(\.mark) == [.paused, .idle, .running])
}

@Test func aJobThatNeedsAttentionShowsAtTheTopAndReturnsToItsPlace() {
    let arranged = arrangement("a", headings: [heading("sre", "b", "c", "d")])
    let blocked = snapshot([entry("a"), entry("b"), entry("c", attention), entry("d")], arranged)
    #expect(blocked.pinned.map(\.id.rawValue) == ["c"])
    #expect(blocked.loose.map(\.id.rawValue) == ["a"])
    #expect(blocked.shownGroups == ["SRE: b d"])
    #expect(blocked.ids == ["c", "a", "b", "d"])
    #expect(blocked.arrangement == arranged)

    let cleared = snapshot([entry("a"), entry("b"), entry("c"), entry("d")], blocked.arrangement)
    #expect(cleared.pinned.isEmpty)
    #expect(cleared.shownGroups == ["SRE: b c d"])
}

/// Its runs are not on hold, so it shows where the person put it.
@Test func aJobWhoseLastRunFailedStaysInItsPlace() {
    let failed = JobStatus.idle(last: LastRun(runID: runID, outcome: .timedOut, endedAt: now), nextFire: utc("2026-12-09T16:00:00Z"))
    let arranged = arrangement("a", headings: [heading("sre", "b", "c")])
    let shown = snapshot([entry("a"), entry("b", failed), entry("c", attention)], arranged)
    #expect(shown.pinned.map(\.id.rawValue) == ["c"])
    #expect(shown.loose.map(\.id.rawValue) == ["a"])
    #expect(shown.shownGroups == ["SRE: b"])
    #expect(shown.rows.map(\.mark) == [.attention, .idle, .failed])
}

@Test func jobsThatNeedAttentionShowAtTheTopInTheOrderOfTheArrangement() {
    let arranged = arrangement("a", "b", headings: [heading("sre", "c")])
    #expect(snapshot([entry("a"), entry("b", attention), entry("c", attention)], arranged).ids == ["b", "c", "a"])
}

@Test func aJobThatTheArrangementDoesNotHoldShowsAtTheEndOfTheJobsAboveTheFirstHeading() {
    let arranged = arrangement("b", headings: [heading("sre", "a")])
    let shown = snapshot([entry("a"), entry("b"), entry("later", idle(at: 20)), entry("sooner", idle(at: 12)), entry("going", running)], arranged)
    #expect(shown.loose.map(\.id.rawValue) == ["b", "going", "sooner", "later"])
    #expect(shown.shownGroups == ["SRE: a"])
    #expect(shown.arrangement == arrangement("b", "going", "sooner", "later", headings: [heading("sre", "a")]))

    #expect(snapshot([entry("a"), entry("b"), entry("new", running)], arrangement("b", "a")).ids == ["b", "a", "new"])
}

@Test func aJobThatTheArrangementDoesNotHoldAndThatAsksForAHeadingShowsAtTheEndOfTheJobsUnderIt() {
    let arranged = arrangement("a", headings: [heading("sre", "b"), heading("cost", "c")])
    let entries = [
        entry("a"), entry("b"), entry("c"), entry("later", idle(at: 20), under: "sre"), entry("sooner", idle(at: 12), under: "sre"),
        entry("loose"),
    ]
    let shown = snapshot(entries, arranged)
    #expect(shown.loose.map(\.id.rawValue) == ["a", "loose"])
    #expect(shown.shownGroups == ["SRE: b sooner later", "COST: c"])
    #expect(shown.arrangement == arrangement("a", "loose", headings: [heading("sre", "b", "sooner", "later"), heading("cost", "c")]))
}

@Test func aJobThatAsksForAHeadingAndNeedsAttentionShowsAtTheTopAndThenUnderTheHeading() {
    let arranged = arrangement("a", headings: [heading("sre", "b")])
    let blocked = snapshot([entry("a"), entry("b"), entry("new", attention, under: "sre")], arranged)
    #expect(blocked.ids == ["new", "a", "b"])
    #expect(blocked.shownGroups == ["SRE: b"])
    #expect(snapshot([entry("a"), entry("b"), entry("new")], blocked.arrangement).shownGroups == ["SRE: b new"])
}

@Test func aJobThatAsksForAHeadingThatTheArrangementDoesNotHaveShowsWhereAJobThatAsksForNoneDoes() {
    let arranged = arrangement("a", headings: [heading("sre", "b")])
    let shown = snapshot([entry("a"), entry("b"), entry("new", under: "deleted")], arranged)
    #expect(shown.loose.map(\.id.rawValue) == ["a", "new"])
    #expect(shown.shownGroups == ["SRE: b"])
    #expect(snapshot([entry("new", under: "sre")]).ids == ["new"])
}

@Test func aJobThatTheArrangementHoldsStaysWhereItIsWhicheverHeadingItAskedFor() {
    let arranged = arrangement("a", headings: [heading("sre", "b"), heading("cost")])
    let shown = snapshot([entry("a", under: "sre"), entry("b", under: "cost")], arranged)
    #expect(shown.loose.map(\.id.rawValue) == ["a"])
    #expect(shown.shownGroups == ["SRE: b", "COST: "])
    #expect(shown.arrangement == arranged)
}

/// The first change starts from the arrangement of the snapshot, which holds every job where the panel shows it.
@Test func theFirstChangeKeepsTheOrderAsShownAndFromThenOnNothingMovesOnItsOwn() {
    let shown = snapshot([entry("p", paused), entry("i", idle(at: 12)), entry("r", running), entry("x", attention)])
    #expect(shown.ids == ["x", "r", "i", "p"])
    let arranged = shown.arrangement.applying(.move(job("p"), to: .before(job("r"))))
    #expect(arranged == arrangement("x", "p", "r", "i"))

    let later = snapshot([entry("p", running), entry("i", paused), entry("r", idle(at: 20)), entry("x", idle(at: 11))], arranged)
    #expect(later.ids == ["x", "p", "r", "i"])
    #expect(later.arrangement == arranged)
}

@Test func aHeadingWithNoJobsUnderItShowsAndSoDoesOneWhoseJobsAreAllGone() {
    let arranged = arrangement("a", headings: [heading("empty"), heading("gone", "deleted")])
    let shown = snapshot([entry("a")], arranged)
    #expect(shown.shownGroups == ["EMPTY: ", "GONE: "])
    #expect(shown.ids == ["a"])
}

@Test func theIDsOfJobsThatThePanelCannotShowAreIgnoredAndKeepTheirPlaces() {
    let arranged = arrangement("unreadable", "a", headings: [heading("sre", "b", "deleted")])
    let shown = snapshot([entry("a"), entry("b")], arranged)
    #expect(shown.ids == ["a", "b"])
    #expect(shown.arrangement == arranged)

    let moved = shown.arrangement.applying(.move(job("b"), to: .before(job("a"))))
    #expect(moved == arrangement("unreadable", "b", "a", headings: [heading("sre", "deleted")]))
    #expect(snapshot([entry("a"), entry("b"), entry("unreadable")], moved).ids == ["unreadable", "b", "a"])
}

struct MoveCase: CustomTestStringConvertible, Sendable {
    let name: String
    let change: Arrangement.Change
    let expected: Arrangement

    var testDescription: String { name }
}

private let sre = HeadingID("sre")!
private let cost = HeadingID("cost")!
private let none = HeadingID("none")!
private let start = arrangement("a", "b", headings: [heading("sre", "c", "d"), heading("cost", "e"), heading("none")])

private let moveCases: [MoveCase] = [
    MoveCase(name: "above a job that is above every heading", change: .move(job("d"), to: .before(job("a"))),
             expected: arrangement("d", "a", "b", headings: [heading("sre", "c"), heading("cost", "e"), heading("none")])),
    MoveCase(name: "above a job under a heading", change: .move(job("a"), to: .before(job("d"))),
             expected: arrangement("b", headings: [heading("sre", "c", "a", "d"), heading("cost", "e"), heading("none")])),
    MoveCase(name: "right under a heading", change: .move(job("e"), to: .before(job("c"))),
             expected: arrangement("a", "b", headings: [heading("sre", "e", "c", "d"), heading("cost"), heading("none")])),
    MoveCase(name: "down under the same heading", change: .move(job("c"), to: .end(of: sre)),
             expected: arrangement("a", "b", headings: [heading("sre", "d", "c"), heading("cost", "e"), heading("none")])),
    MoveCase(name: "to a heading with no jobs", change: .move(job("a"), to: .end(of: none)),
             expected: arrangement("b", headings: [heading("sre", "c", "d"), heading("cost", "e"), heading("none", "a")])),
    MoveCase(name: "to the end of the jobs above every heading", change: .move(job("e"), to: .end(of: nil)),
             expected: arrangement("a", "b", "e", headings: [heading("sre", "c", "d"), heading("cost"), heading("none")])),
    MoveCase(name: "a heading with its jobs above another heading", change: .moveHeading(cost, before: sre),
             expected: arrangement("a", "b", headings: [heading("cost", "e"), heading("sre", "c", "d"), heading("none")])),
    MoveCase(name: "a heading with its jobs to the end", change: .moveHeading(sre, before: nil),
             expected: arrangement("a", "b", headings: [heading("cost", "e"), heading("none"), heading("sre", "c", "d")])),
    MoveCase(name: "a new heading at the end", change: .addHeading(HeadingID("new")!, name: "New Heading"),
             expected: Arrangement(loose: start.loose, headings: start.headings + [Heading(id: HeadingID("new")!, name: "New Heading")])),
    MoveCase(name: "a heading's name, without the blanks around it", change: .renameHeading(cost, to: "  Cost reports\n"),
             expected: arrangement("a", "b", headings: [heading("sre", "c", "d"), Heading(id: cost, name: "Cost reports", jobs: [job("e")]), heading("none")])),
    MoveCase(name: "deleting a heading leaves its jobs under the heading above", change: .deleteHeading(cost),
             expected: arrangement("a", "b", headings: [heading("sre", "c", "d", "e"), heading("none")])),
    MoveCase(name: "deleting the first heading leaves its jobs under no heading", change: .deleteHeading(sre),
             expected: arrangement("a", "b", "c", "d", headings: [heading("cost", "e"), heading("none")])),
]

@Test(arguments: moveCases)
func aChangeMoves(_ test: MoveCase) {
    #expect(start.applying(test.change) == test.expected)
}

@Test func deletingAHeadingKeepsEveryRowWhereItIs() {
    let entries = ["a", "b", "c", "d", "e"].map { entry($0) }
    #expect(snapshot(entries, start).ids == ["a", "b", "c", "d", "e"])
    for id in [sre, cost, none] {
        #expect(snapshot(entries, start.applying(.deleteHeading(id))).ids == ["a", "b", "c", "d", "e"])
    }
}

@Test func moveToOffersTheJobsAboveEveryHeadingAndEachHeadingButWhereTheJobIs() {
    let shown = snapshot(["a", "b", "c", "d", "e"].map { entry($0) }, start)
    #expect(shown.moveTargets(of: job("a")).map(\.title) == ["SRE", "COST", "NONE"])
    #expect(shown.moveTargets(of: job("c")).map(\.title) == ["No heading", "COST", "NONE"])
    #expect(shown.moveTargets(of: job("e")).map(\.title) == ["No heading", "SRE", "NONE"])
    #expect(shown.moveTargets(of: job("e")).map(\.id) == [nil, sre, none])
    #expect(snapshot([entry("a"), entry("b")], arrangement("a", "b")).moveTargets(of: job("a")).isEmpty)
    #expect(snapshot([entry("a"), entry("b")]).moveTargets(of: job("a")).isEmpty)
}

@Test func moveToMovesAJobAfterTheLastJobOfAHeadingOrAfterTheLastJobAboveEveryHeading() throws {
    let shown = snapshot(["a", "b", "c", "d", "e"].map { entry($0) }, start)
    func moving(_ id: String, to title: String) throws -> Arrangement {
        let target = try #require(shown.moveTargets(of: job(id)).first { $0.title == title })
        return shown.arrangement.applying(target.change)
    }
    #expect(try moving("a", to: "SRE") == arrangement("b", headings: [heading("sre", "c", "d", "a"), heading("cost", "e"), heading("none")]))
    #expect(try moving("c", to: "No heading") == arrangement("a", "b", "c", headings: [heading("sre", "d"), heading("cost", "e"), heading("none")]))
    #expect(try moving("e", to: "NONE") == arrangement("a", "b", headings: [heading("sre", "c", "d"), heading("cost"), heading("none", "e")]))
}

@Test func aJobThatNeedsAttentionMovesAndShowsInItsNewPlaceOnceItNoLongerNeedsAttention() throws {
    let blocked = snapshot([entry("a"), entry("b"), entry("c", attention), entry("d"), entry("e")], start)
    let target = try #require(blocked.moveTargets(of: job("c")).first { $0.title == "COST" })
    let moved = blocked.arrangement.applying(target.change)
    let stillBlocked = snapshot([entry("a"), entry("b"), entry("c", attention), entry("d"), entry("e")], moved)
    #expect(stillBlocked.ids == ["c", "a", "b", "d", "e"])
    #expect(stillBlocked.shownGroups == ["SRE: d", "COST: e", "NONE: "])
    #expect(snapshot(["a", "b", "c", "d", "e"].map { entry($0) }, moved).shownGroups == ["SRE: d", "COST: e c", "NONE: "])
}

@Test func deletingAHeadingAsksFirstWhenAJobThatShowsIsUnderItAndSaysWhereTheJobsGo() {
    let arranged = arrangement("a", headings: [heading("sre", "b", "c"), heading("cost", "d"), heading("ops", "e", "f"), heading("none")])
    let shown = snapshot(["a", "b", "c", "d", "e", "f"].map { entry($0) }, arranged)
    #expect(shown.deleteQuestion(for: sre) == "Delete the heading SRE? Its 2 jobs stay, with no heading.")
    #expect(shown.deleteQuestion(for: cost) == "Delete the heading COST? Its job stays and moves under SRE.")
    #expect(shown.deleteQuestion(for: HeadingID("ops")!) == "Delete the heading OPS? Its 2 jobs stay and move under COST.")
    #expect(shown.deleteQuestion(for: none) == nil)
    #expect(shown.deleteQuestion(for: HeadingID("unknown")!) == nil)
    let first = snapshot(["a", "b"].map { entry($0) }, arrangement("a", headings: [heading("sre", "b")]))
    #expect(first.deleteQuestion(for: sre) == "Delete the heading SRE? Its job stays, with no heading.")
}

@Test func aJobThatNeedsAttentionCountsForTheQuestionAndAJobThatIsGoneDoesNot() {
    let arranged = arrangement("a", headings: [heading("sre", "b"), heading("cost", "c", "deleted"), heading("gone", "deleted-too")])
    let shown = snapshot([entry("a"), entry("b"), entry("c", attention)], arranged)
    #expect(shown.deleteQuestion(for: cost) == "Delete the heading COST? Its job stays and moves under SRE.")
    #expect(shown.deleteQuestion(for: HeadingID("gone")!) == nil)
}

private let unchangingCases: [MoveCase] = [
    MoveCase(name: "a job above itself", change: .move(job("c"), to: .before(job("c"))), expected: start),
    MoveCase(name: "a job to where it is, at the end", change: .move(job("d"), to: .end(of: sre)), expected: start),
    MoveCase(name: "a job that it does not hold", change: .move(job("unknown"), to: .end(of: nil)), expected: start),
    MoveCase(name: "a job above one that it does not hold", change: .move(job("a"), to: .before(job("unknown"))), expected: start),
    MoveCase(name: "a job to a heading that it does not hold", change: .move(job("a"), to: .end(of: HeadingID("unknown"))), expected: start),
    MoveCase(name: "a heading above itself", change: .moveHeading(sre, before: sre), expected: start),
    MoveCase(name: "a heading to where it is", change: .moveHeading(sre, before: cost), expected: start),
    MoveCase(name: "a heading above one that it does not hold", change: .moveHeading(sre, before: HeadingID("unknown")), expected: start),
    MoveCase(name: "a heading that it holds already", change: .addHeading(sre, name: "Again"), expected: start),
    MoveCase(name: "an empty name", change: .renameHeading(sre, to: ""), expected: start),
    MoveCase(name: "a name of blanks", change: .renameHeading(sre, to: " \n"), expected: start),
    MoveCase(name: "a heading that is gone", change: .deleteHeading(HeadingID("unknown")!), expected: start),
]

@Test(arguments: unchangingCases)
func aChangeChangesNothing(_ test: MoveCase) {
    #expect(start.applying(test.change) == start)
}

@Test func anArrangementKeepsTheFirstOfTheJobsAndHeadingsThatAppearTwice() {
    let twice = Arrangement(
        loose: [job("a"), job("a"), job("b")],
        headings: [heading("sre", "b", "c"), heading("cost", "d"), heading("sre", "e", "a"), heading("none", "c")]
    )
    #expect(twice == arrangement("a", "b", headings: [heading("sre", "c"), heading("cost", "d", "e"), heading("none")]))
    #expect(twice.jobs == ["a", "b", "c", "d", "e"].map(job))
}

// Where each item of the list is, as the panel measures it: the row of a job that needs attention, two rows above the
// first heading, a heading with two rows, a heading with its hint, and a heading with one row.
private let layoutArrangement = arrangement("a", "b", headings: [heading("sre", "c", "p", "d"), heading("none"), heading("cost", "e")])
private let layout = snapshot(["a", "b", "c", "d", "e"].map { entry($0) } + [entry("p", attention)], layoutArrangement)
private let spans: [ListItem: ClosedRange<Double>] = [
    .job(job("p")): 0...50, .job(job("a")): 50...100, .job(job("b")): 100...150,
    .heading(sre): 150...180, .job(job("c")): 180...230, .job(job("d")): 230...280,
    .heading(none): 280...310, .hint(none): 310...340,
    .heading(cost): 340...370, .job(job("e")): 370...420,
]
private let whole = 0.0...420.0

struct DropCase: CustomTestStringConvertible, Sendable {
    let name: String
    let dragged: Dragged
    let height: Double
    let expected: Drop?

    var testDescription: String { "\(name), at \(Int(height))" }
}

private func moved(_ id: String, _ place: Arrangement.Place, line: Double) -> Drop {
    Drop(change: .move(job(id), to: place), line: line)
}

private let dropCases: [DropCase] = [
    DropCase(name: "over itself", dragged: .job(job("a")), height: 60, expected: nil),
    DropCase(name: "over the line under itself", dragged: .job(job("a")), height: 95, expected: nil),
    DropCase(name: "over the line above itself", dragged: .job(job("b")), height: 105, expected: nil),
    DropCase(name: "over the upper half of a row", dragged: .job(job("b")), height: 70, expected: moved("b", .before(job("a")), line: 50)),
    DropCase(name: "over a row that shows at the top because its job needs attention", dragged: .job(job("b")), height: 10,
             expected: moved("b", .before(job("a")), line: 50)),
    DropCase(name: "over the lower half of the last row above the first heading", dragged: .job(job("a")), height: 140,
             expected: moved("a", .end(of: nil), line: 150)),
    DropCase(name: "over the upper half of a heading", dragged: .job(job("a")), height: 160, expected: moved("a", .end(of: nil), line: 150)),
    DropCase(name: "over the lower half of a heading", dragged: .job(job("a")), height: 170, expected: moved("a", .before(job("c")), line: 180)),
    DropCase(name: "between two rows under a heading", dragged: .job(job("a")), height: 225, expected: moved("a", .before(job("d")), line: 230)),
    DropCase(name: "over the lower half of the last row under a heading", dragged: .job(job("a")), height: 270,
             expected: moved("a", .end(of: sre), line: 280)),
    DropCase(name: "leaving a heading from its first row", dragged: .job(job("c")), height: 160, expected: moved("c", .end(of: nil), line: 150)),
    DropCase(name: "over the lower half of a heading with no rows", dragged: .job(job("a")), height: 300, expected: moved("a", .end(of: none), line: 310)),
    DropCase(name: "over the hint of a heading with no rows", dragged: .job(job("a")), height: 320, expected: moved("a", .end(of: none), line: 310)),
    DropCase(name: "over the lower half of the hint", dragged: .job(job("a")), height: 335, expected: moved("a", .end(of: none), line: 340)),
    DropCase(name: "over the upper half of the heading after one with no rows", dragged: .job(job("a")), height: 350,
             expected: moved("a", .end(of: none), line: 340)),
    DropCase(name: "over the lower half of the last row", dragged: .job(job("a")), height: 410, expected: moved("a", .end(of: cost), line: 420)),
    DropCase(name: "below the last row", dragged: .job(job("a")), height: 1000, expected: moved("a", .end(of: cost), line: 420)),
    DropCase(name: "the last row under its own heading", dragged: .job(job("e")), height: 500, expected: nil),
    DropCase(name: "a heading over the rows above the first heading", dragged: .heading(cost), height: 60,
             expected: Drop(change: .moveHeading(cost, before: sre), line: 150)),
    DropCase(name: "a heading over the upper half of another heading's rows", dragged: .heading(cost), height: 200,
             expected: Drop(change: .moveHeading(cost, before: sre), line: 150)),
    DropCase(name: "a heading over the lower half of another heading's rows", dragged: .heading(cost), height: 260,
             expected: Drop(change: .moveHeading(cost, before: none), line: 280)),
    DropCase(name: "a heading over the heading above it", dragged: .heading(cost), height: 320, expected: nil),
    DropCase(name: "the last heading over its own rows", dragged: .heading(cost), height: 400, expected: nil),
    DropCase(name: "a heading below the last row", dragged: .heading(sre), height: 415, expected: Drop(change: .moveHeading(sre, before: nil), line: 420)),
    DropCase(name: "a heading over the heading under it", dragged: .heading(sre), height: 290, expected: nil),
    DropCase(name: "a heading over the heading after the next", dragged: .heading(sre), height: 345,
             expected: Drop(change: .moveHeading(sre, before: cost), line: 340)),
    DropCase(name: "a row that went to the top during the drag because its job needs attention", dragged: .job(job("p")), height: 240, expected: nil),
    DropCase(name: "a row whose job is gone", dragged: .job(job("gone")), height: 240, expected: nil),
    DropCase(name: "a heading that is gone", dragged: .heading(HeadingID("gone")!), height: 240, expected: nil),
]

@Test(arguments: dropCases)
func aDropLandsAtTheNearestLineThatTheDraggedRowCanGoTo(_ test: DropCase) {
    #expect(layout.drop(of: test.dragged, at: test.height, spans: spans, showing: whole) == test.expected)
}

/// A list taller than the panel scrolls, and a line of the part that does not show is no place to land.
@Test func aDropLandsOnlyAtALineOfThePartOfTheListThatShows() {
    #expect(layout.drop(of: .job(job("a")), at: 225, spans: spans, showing: 0...228) == moved("a", .before(job("c")), line: 180))
    #expect(layout.drop(of: .job(job("a")), at: 225, spans: spans, showing: 185...228) == nil)
    #expect(layout.drop(of: .job(job("b")), at: 10, spans: spans, showing: 0...40) == nil)
    #expect(layout.drop(of: .heading(cost), at: 200, spans: spans, showing: 160...300) == Drop(change: .moveHeading(cost, before: none), line: 280))
}

/// The arrangement holds p between c and d, but p shows at the top, so the place names the row under the line.
@Test func aDropLandsWhereThePersonSeesItAlsoBesideAJobThatShowsAtTheTop() throws {
    let drop = try #require(layout.drop(of: .job(job("a")), at: 232, spans: spans, showing: whole))
    let dropped = layout.arrangement.applying(drop.change)
    let entries = ["a", "b", "c", "d", "e"].map { entry($0) }
    #expect(snapshot(entries + [entry("p", attention)], dropped).shownGroups == ["SRE: c a d", "NONE: ", "COST: e"])
    #expect(snapshot(entries + [entry("p")], dropped).shownGroups == ["SRE: c p a d", "NONE: ", "COST: e"])
}

@Test func withNoRowsAboveTheFirstHeadingAJobLeavesTheHeadingsAtTheLineAboveIt() {
    let shown = snapshot([entry("c"), entry("d")], arrangement(headings: [heading("sre", "c", "d")]))
    let spans: [ListItem: ClosedRange<Double>] = [.heading(sre): 0...30, .job(job("c")): 30...80, .job(job("d")): 80...130]
    #expect(shown.drop(of: .job(job("d")), at: 4, spans: spans, showing: 0...130) == moved("d", .end(of: nil), line: 0))
    #expect(shown.drop(of: .job(job("d")), at: 28, spans: spans, showing: 0...130) == moved("d", .before(job("c")), line: 30))
}

@Test func aPressGrabsARowOrAHeadingButNotARowAtTheTopBecauseItsJobNeedsAttentionAndNotAHint() {
    #expect(layout.grabbed(at: 10, spans: spans) == nil)
    #expect(layout.grabbed(at: 60, spans: spans) == .job(job("a")))
    #expect(layout.grabbed(at: 160, spans: spans) == .heading(sre))
    #expect(layout.grabbed(at: 240, spans: spans) == .job(job("d")))
    #expect(layout.grabbed(at: 320, spans: spans) == nil)
    #expect(layout.grabbed(at: 500, spans: spans) == nil)
}

/// For the actions that move a row without a drag.
@Test func aStepMovesToTheNextPlaceUpOrDownTheListAcrossHeadings() {
    func steps(_ dragged: Dragged, up: Bool) -> [Arrangement.Change] {
        var shown = layout
        var changes: [Arrangement.Change] = []
        while let change = shown.step(dragged, up: up) {
            changes.append(change)
            shown = snapshot(["a", "b", "c", "d", "e"].map { entry($0) } + [entry("p", attention)], shown.arrangement.applying(change))
        }
        return changes
    }
    #expect(steps(.job(job("a")), up: true) == [])
    #expect(steps(.job(job("a")), up: false) == [
        .move(job("a"), to: .end(of: nil)), .move(job("a"), to: .before(job("c"))), .move(job("a"), to: .before(job("d"))),
        .move(job("a"), to: .end(of: sre)), .move(job("a"), to: .end(of: none)), .move(job("a"), to: .before(job("e"))),
        .move(job("a"), to: .end(of: cost)),
    ])
    #expect(steps(.job(job("e")), up: true).prefix(3) == [
        .move(job("e"), to: .end(of: none)), .move(job("e"), to: .end(of: sre)), .move(job("e"), to: .before(job("d"))),
    ])
    #expect(steps(.heading(cost), up: true) == [.moveHeading(cost, before: none), .moveHeading(cost, before: sre)])
    #expect(steps(.heading(sre), up: false) == [.moveHeading(sre, before: cost), .moveHeading(sre, before: nil)])
    #expect(steps(.job(job("p")), up: false) == [])
}

@Test func theArrangementLastsAcrossLaunchesInTheJugiHome() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder)
        #expect(store.readArrangement() == Arrangement.Kept())
        try store.saveArrangement(start)
        #expect(Store(home: folder).readArrangement() == Arrangement.Kept(start))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(component: "arrangement.json"))) as? [String: Any]
        #expect(saved.map { Set($0.keys) } == ["loose", "headings"])
        try store.saveArrangement(Arrangement())
        #expect(Store(home: folder).readArrangement() == Arrangement.Kept())
    }
}

/// The file that the app kept in its own folder named the jugi home, and reads as it did there once it is in the home.
@Test func aFileThatNamesAJugiHomeReads() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder)
        try write("""
            {"home": "/Users/someone/.jugi", "loose": ["a"], "headings": [{"id": "sre", "name": "SRE", "jobs": ["c", "d"]}]}
            """, to: store.arrangementFile)
        #expect(store.readArrangement() == Arrangement.Kept(arrangement("a", headings: [heading("sre", "c", "d")])))
    }
}

@Test func readingDropsWhatIsNotAnIDAndKeepsTheFirstOfWhatAppearsTwice() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder)
        try write("""
            {"loose": ["a", "Not An ID", "a", ""],
             "headings": [{"id": "sre", "name": "SRE", "jobs": ["b", "a", "-x"]}, {"id": "", "name": "Lost", "jobs": ["c"]},
                          {"id": "cost", "name": "COST", "jobs": ["d", "b"]}, {"id": "sre", "name": "Again", "jobs": ["e"]}]}
            """, to: store.arrangementFile)
        #expect(store.readArrangement() == Arrangement.Kept(arrangement("a", headings: [heading("sre", "b"), heading("cost", "d", "e")])))
    }
}

@Test(arguments: ["", "not JSON", "[]", #"{"home": "/Users/someone/.jugi"}"#, #"{"loose": "a", "headings": []}"#])
func aFileThatCannotBeReadGivesNoArrangementAndOneLineThatNamesItUntilAChangeReplacesIt(_ text: String) throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder)
        try write(text, to: store.arrangementFile)
        let kept = store.readArrangement()
        #expect(kept.arrangement == Arrangement())
        let problem = try #require(kept.problem)
        #expect(problem.hasPrefix(store.arrangementFile.path + ": "))
        #expect(!problem.contains("\n"))

        let shown = snapshot([entry("b"), entry("a", running)], kept.arrangement, problems: ["jobs/c/job.json: It is not valid JSON."], unreadable: kept.problem)
        #expect(shown.ids == ["a", "b"])
        #expect(shown.problems == ["jobs/c/job.json: It is not valid JSON.", problem + " The panel shows the automatic order until you arrange it again."])

        try store.saveArrangement(shown.arrangement.applying(.move(job("b"), to: .before(job("a")))))
        #expect(store.readArrangement() == Arrangement.Kept(arrangement("b", "a")))
    }
}

/// The icon and the words for an empty panel are about jobs, so a problem with the arrangement changes neither.
@Test func anArrangementThatCannotBeReadIsListedWithoutChangingTheIconOrTheWordsForNoJobs() {
    let shown = snapshot([], unreadable: "arrangement.json: It is not an arrangement that jugi wrote.")
    #expect(shown.problems == ["arrangement.json: It is not an arrangement that jugi wrote. The panel shows the automatic order until you arrange it again."])
    #expect(shown.look == .normal)
    #expect(shown.emptyMessage != nil)
}

@Test func aFileThatCannotBeOpenedGivesTheReason() throws {
    try withTemporaryFolder { folder in
        let store = Store(home: folder)
        try FileManager.default.createDirectory(at: store.arrangementFile, withIntermediateDirectories: true)
        let kept = store.readArrangement()
        #expect(kept.arrangement == Arrangement())
        #expect(kept.problem?.hasPrefix(store.arrangementFile.path + ": ") == true)
    }
}

/// The app's banner puts the error after "jugi could not keep how you arranged the panel in".
@Test func whenTheArrangementCannotBeSavedTheErrorNamesTheFile() throws {
    try withTemporaryFolder { folder in
        let home = folder.appending(component: "home")
        try write("", to: home)
        let store = Store(home: home)
        let error = #expect(throws: JugiError.self) { try store.saveArrangement(start) }
        guard case .fileSystem(let path, _)? = error else { throw Failure("saving gave \(String(describing: error))") }
        #expect(path == store.arrangementFile.path)
        #expect(store.readArrangement().arrangement == Arrangement())
    }
}

/// What --dump-state prints: the rows in the panel's order, which rows are at the top, and each heading with its rows.
@Test func theJSONOfTheSnapshotHasTheRowsInThePanelsOrderAndTheHeadings() throws {
    guard case .object(let shown) = layout.json else { throw Failure("the snapshot JSON is not an object") }
    func value(_ key: String) -> String? { shown.first { $0.key == key }?.value.serialized(expandedLevels: 0) }
    guard case .array(let rows)? = shown.first(where: { $0.key == "rows" })?.value else { throw Failure("the snapshot JSON has no rows") }
    let ids = rows.map { row -> String in
        guard case .object(let keys) = row, case .string(let id)? = keys.first(where: { $0.key == "id" })?.value else { return "?" }
        return id
    }
    #expect(ids == ["p", "a", "b", "c", "d", "e"])
    #expect(value("pinned") == #"["p"]"#)
    #expect(value("headings") == """
        [{"id": "sre", "name": "SRE", "jobs": ["c", "d"]}, {"id": "none", "name": "NONE", "jobs": []}, \
        {"id": "cost", "name": "COST", "jobs": ["e"]}]
        """)
}
