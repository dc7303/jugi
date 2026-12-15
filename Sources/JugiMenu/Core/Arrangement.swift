import Foundation
import JugiCore

/// How the person arranged the panel: the jobs above every heading, then each heading with the jobs under it. A job
/// appears at most once, and so does a heading. It keeps the jobs that the panel cannot show now, such as a job that
/// was deleted, in their places.
public struct Arrangement: Equatable, Sendable {
    public private(set) var loose: [JobID]
    public private(set) var headings: [Heading]

    /// Keeps the first of the jobs and of the headings that appear twice. The jobs under a heading that appears again
    /// stay in their place, under the heading above them.
    public init(loose: [JobID] = [], headings: [Heading] = []) {
        var seen: Set<JobID> = []
        self.loose = loose.filter { seen.insert($0).inserted }
        self.headings = []
        for heading in headings {
            let jobs = heading.jobs.filter { seen.insert($0).inserted }
            if self.headings.contains(where: { $0.id == heading.id }) {
                self.headings[self.headings.count - 1].jobs += jobs
            } else {
                self.headings.append(Heading(id: heading.id, name: heading.name, jobs: jobs))
            }
        }
    }

    /// Every job that it holds, from the top of the panel down.
    public var jobs: [JobID] { loose + headings.flatMap(\.jobs) }
}

/// A short name that the person gave to the jobs that follow it in the panel. It exists only in the panel.
public struct Heading: Identifiable, Equatable, Sendable {
    public let id: HeadingID
    public var name: String
    public var jobs: [JobID]

    public init(id: HeadingID, name: String, jobs: [JobID] = []) {
        self.id = id
        self.name = name
        self.jobs = jobs
    }
}

/// Tells a heading from the others, also after the person renames it. The app makes one up for each new heading.
public struct HeadingID: Hashable, Sendable {
    public let rawValue: String

    /// nil for an empty string.
    public init?(_ rawValue: String) {
        guard !rawValue.isEmpty else { return nil }
        self.rawValue = rawValue
    }

    public static func random() -> HeadingID {
        HeadingID(trusted: UUID().uuidString.lowercased())
    }

    private init(trusted rawValue: String) { self.rawValue = rawValue }
}

extension Arrangement {
    /// A place that a job can go to.
    public enum Place: Equatable, Sendable {
        /// Right above this job, under the heading that the job is under.
        case before(JobID)
        /// After the last job under this heading, or with nil after the last job above every heading.
        case end(of: HeadingID?)
    }

    /// What the person changes in the panel.
    public enum Change: Equatable, Sendable {
        case move(JobID, to: Place)
        /// Moves the heading with its jobs to above another heading, or with nil to the end.
        case moveHeading(HeadingID, before: HeadingID?)
        /// Adds a heading with no jobs at the end.
        case addHeading(HeadingID, name: String)
        /// A name of only blanks keeps the old one.
        case renameHeading(HeadingID, to: String)
        /// The jobs under the heading stay in their place, so they join the heading above, or the jobs above every heading.
        case deleteHeading(HeadingID)
    }

    /// The arrangement after `change`. It is the same one when the change names a job or a heading that it does not
    /// hold, or changes nothing.
    public func applying(_ change: Change) -> Arrangement {
        var next = self
        switch change {
        case .move(let job, let place):
            guard place != .before(job), next.remove(job), next.insert(job, at: place) else { return self }
        case .moveHeading(let id, let other):
            guard id != other, let from = index(of: id) else { return self }
            let heading = next.headings.remove(at: from)
            if let other {
                guard let to = next.index(of: other) else { return self }
                next.headings.insert(heading, at: to)
            } else {
                next.headings.append(heading)
            }
        case .addHeading(let id, let name):
            guard index(of: id) == nil else { return self }
            next.headings.append(Heading(id: id, name: name))
        case .renameHeading(let id, let name):
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, let index = index(of: id) else { return self }
            next.headings[index].name = name
        case .deleteHeading(let id):
            guard let index = index(of: id) else { return self }
            let jobs = next.headings.remove(at: index).jobs
            if index == 0 {
                next.loose += jobs
            } else {
                next.headings[index - 1].jobs += jobs
            }
        }
        return next
    }

    private func index(of heading: HeadingID) -> Int? {
        headings.firstIndex { $0.id == heading }
    }

    private mutating func remove(_ job: JobID) -> Bool {
        if let index = loose.firstIndex(of: job) {
            loose.remove(at: index)
            return true
        }
        for heading in headings.indices {
            if let index = headings[heading].jobs.firstIndex(of: job) {
                headings[heading].jobs.remove(at: index)
                return true
            }
        }
        return false
    }

    private mutating func insert(_ job: JobID, at place: Place) -> Bool {
        switch place {
        case .before(let other):
            if let index = loose.firstIndex(of: other) {
                loose.insert(job, at: index)
                return true
            }
            for heading in headings.indices {
                if let index = headings[heading].jobs.firstIndex(of: other) {
                    headings[heading].jobs.insert(job, at: index)
                    return true
                }
            }
            return false
        case .end(of: nil):
            loose.append(job)
            return true
        case .end(of: let heading?):
            guard let index = index(of: heading) else { return false }
            headings[index].jobs.append(job)
            return true
        }
    }
}

extension Arrangement {
    /// What `arrangement.json` gives for a jugi home.
    public struct Kept: Equatable, Sendable {
        /// Empty when there is no file, or the file is about another jugi home or cannot be read. The panel then shows
        /// the automatic order.
        public var arrangement: Arrangement
        /// Why the file cannot be read, as a line for the panel's list of problems.
        public var problem: String?

        public init(_ arrangement: Arrangement = Arrangement(), problem: String? = nil) {
            self.arrangement = arrangement
            self.problem = problem
        }
    }
}

extension MenuFiles {
    /// How the person arranged the panel for the jugi home that the app reads.
    var arrangement: URL { folder.appending(component: "arrangement.json") }

    /// What the file holds when it is about `home`, and otherwise nothing. It drops the ids that are not ids of jobs or
    /// headings, and keeps the first of those that appear twice.
    public func readArrangement(about home: URL) -> Arrangement.Kept {
        let data: Data
        do {
            data = try Data(contentsOf: arrangement)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Arrangement.Kept()
        } catch {
            return Arrangement.Kept(problem: unreadable(sentence(error.localizedDescription)))
        }
        guard let record = try? JSONDecoder().decode(Record.self, from: data) else {
            return Arrangement.Kept(problem: unreadable("It is not an arrangement that jugi wrote."))
        }
        guard record.home == home.path else { return Arrangement.Kept() }
        return Arrangement.Kept(Arrangement(
            loose: record.loose.compactMap { try? JobID($0) },
            headings: record.headings.compactMap { heading in
                HeadingID(heading.id).map { Heading(id: $0, name: heading.name, jobs: heading.jobs.compactMap { try? JobID($0) }) }
            }
        ))
    }

    /// Replaces the file with `arrangement` and the jugi home that it is about.
    public func keep(_ arrangement: Arrangement, about home: URL) throws(StartError) {
        let json = JSONValue.object([
            ("home", .string(home.path)),
            ("loose", .array(arrangement.loose.map { .string($0.rawValue) })),
            ("headings", .array(arrangement.headings.map { heading in
                .object([
                    ("id", .string(heading.id.rawValue)), ("name", .string(heading.name)),
                    ("jobs", .array(heading.jobs.map { .string($0.rawValue) })),
                ])
            })),
        ])
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data((json.serialized(expandedLevels: 2) + "\n").utf8).write(to: self.arrangement, options: .atomic)
        } catch {
            throw StartError("jugi could not keep how you arranged the panel in \(self.arrangement.path): \(error.localizedDescription)")
        }
    }

    /// Short enough for the four lines that the panel gives a problem.
    private func unreadable(_ problem: String) -> String {
        "\(arrangement.path): \(problem) The panel shows the automatic order until you arrange it again."
    }

    private struct Record: Decodable {
        let home: String
        let loose: [String]
        let headings: [Heading]

        struct Heading: Decodable {
            let id: String
            let name: String
            let jobs: [String]
        }
    }
}
