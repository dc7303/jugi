import JugiCore

/// A place that Move to in a row's menu offers: the jobs above every heading, or a heading.
public struct MoveTarget: Identifiable, Equatable, Sendable {
    /// nil for the jobs above every heading.
    public let id: HeadingID?
    public let title: String
    /// Moves the job after the last job there.
    public let change: Arrangement.Change

    init(_ job: JobID, to heading: HeadingID?, title: String) {
        id = heading
        self.title = title
        change = .move(job, to: .end(of: heading))
    }
}

extension Snapshot {
    /// Where Move to can move `job`: the jobs above every heading, then each heading from the top of the panel down,
    /// except where the job is now. None when the panel has no headings.
    public func moveTargets(of job: JobID) -> [MoveTarget] {
        let headings = arrangement.headings
        guard !headings.isEmpty, arrangement.jobs.contains(job) else { return [] }
        let now = headings.first { $0.jobs.contains(job) }?.id
        let targets = [MoveTarget(job, to: nil, title: "No heading")] + headings.map { MoveTarget(job, to: $0.id, title: $0.name) }
        return targets.filter { $0.id != now }
    }

    /// What the panel asks before it deletes `heading`, or nil when no job that the panel shows is under it, so that it
    /// goes at once. The jobs stay where they are, which puts them under the heading above, or above every heading.
    public func deleteQuestion(for heading: HeadingID) -> String? {
        let headings = arrangement.headings
        guard let index = headings.firstIndex(where: { $0.id == heading }) else { return nil }
        let shown = Set(rows.map(\.id))
        let count = headings[index].jobs.filter(shown.contains).count
        guard count > 0 else { return nil }
        let jobs = count == 1 ? "Its job stays" : "Its \(count) jobs stay"
        let place = index == 0 ? ", with no heading" : " and \(count == 1 ? "moves" : "move") under \(headings[index - 1].name)"
        return "Delete the heading \(headings[index].name)? \(jobs)\(place)."
    }
}
