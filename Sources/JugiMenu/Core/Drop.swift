import JugiCore

/// An item of the panel's list: a job's row, a heading, or the hint that a heading with no rows under it shows.
public enum ListItem: Hashable, Sendable {
    case job(JobID)
    case heading(HeadingID)
    case hint(HeadingID)
}

/// What the person drags in the panel's list. A heading carries the jobs under it.
public enum Dragged: Hashable, Sendable {
    case job(JobID)
    case heading(HeadingID)
}

/// Where a dragged row or heading lands.
public struct Drop: Equatable, Sendable {
    public let change: Arrangement.Change
    /// How far down the list the panel draws the line that shows where it lands.
    public let line: Double

    public init(change: Arrangement.Change, line: Double) {
        self.change = change
        self.line = line
    }
}

extension Snapshot {
    /// What a press at `height` grabs: a job's row, unless it shows at the top because the job needs attention, or a
    /// heading. `spans` says from where to where down the list each item is.
    public func grabbed(at height: Double, spans: [ListItem: ClosedRange<Double>]) -> Dragged? {
        if let row = (loose + groups.flatMap(\.rows)).first(where: { spans[.job($0.id)]?.contains(height) == true }) { return .job(row.id) }
        return groups.first { spans[.heading($0.id)]?.contains(height) == true }.map { .heading($0.id) }
    }

    /// Where `dragged` lands when the person lets go of it at `height`: at the nearest of the lines between rows that it
    /// can go to. nil where it is already. A job goes above a row, right under a heading, or to the end of the jobs
    /// under one. A heading goes above another heading, or to the end. `showing` says from where to where down the list
    /// the part that shows is, and it lands only at a line in that part, so that the person sees where.
    public func drop(of dragged: Dragged, at height: Double, spans: [ListItem: ClosedRange<Double>], showing: ClosedRange<Double>) -> Drop? {
        let lines = places(for: dragged).compactMap { place in
            spans[place.item].map { (line: place.below ? $0.upperBound : $0.lowerBound, change: place.change) }
        }.filter { showing.contains($0.line) }
        guard let nearest = lines.min(by: { abs($0.line - height) < abs($1.line - height) }), let change = nearest.change else { return nil }
        return Drop(change: change, line: nearest.line)
    }

    /// The change that moves `dragged` to the next place up or down the list, or nil when there is none.
    public func step(_ dragged: Dragged, up: Bool) -> Arrangement.Change? {
        let places = places(for: dragged)
        guard let first = places.firstIndex(where: { $0.change == nil }), let last = places.lastIndex(where: { $0.change == nil })
        else { return nil }
        return up ? places[..<first].last?.change : places[(last + 1)...].first?.change
    }

    /// The lines that `dragged` can go to, from the top of the list down: each at the top of an item, or with `below`
    /// at its bottom. A line where it is already has no change. A place names the row under the line, not a count of
    /// rows, because the arrangement also holds jobs that show elsewhere or not at all. There are none for what a press
    /// cannot grab.
    private func places(for dragged: Dragged) -> [(item: ListItem, below: Bool, change: Arrangement.Change?)] {
        var places: [(item: ListItem, below: Bool, change: Arrangement.Change?)] = []
        switch dragged {
        case .job(let job):
            guard (loose + groups.flatMap(\.rows)).contains(where: { $0.id == job }) else { return [] }
            for (heading, rows) in [(HeadingID?.none, loose)] + groups.map({ ($0.id, $0.rows) }) {
                for (index, row) in rows.enumerated() {
                    let stays = row.id == job || (index > 0 && rows[index - 1].id == job)
                    places.append((.job(row.id), false, stays ? nil : .move(job, to: .before(row.id))))
                }
                let end: Arrangement.Change? = rows.last?.id == job ? nil : .move(job, to: .end(of: heading))
                if let last = rows.last {
                    places.append((.job(last.id), true, end))
                } else if let heading {
                    places += [(.heading(heading), true, end), (.hint(heading), true, end)]
                } else if let first = groups.first {
                    places.append((.heading(first.id), false, end))
                }
            }
        case .heading(let heading):
            guard groups.contains(where: { $0.id == heading }) else { return [] }
            for (index, group) in groups.enumerated() {
                let stays = group.id == heading || (index > 0 && groups[index - 1].id == heading)
                places.append((.heading(group.id), false, stays ? nil : .moveHeading(heading, before: group.id)))
            }
            if let last = groups.last {
                let item = last.rows.last.map { ListItem.job($0.id) } ?? .hint(last.id)
                places.append((item, true, last.id == heading ? nil : .moveHeading(heading, before: nil)))
            }
        }
        return places
    }
}
