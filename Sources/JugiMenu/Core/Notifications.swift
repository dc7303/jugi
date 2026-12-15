import Foundation
import JugiCore

/// A notification that the app posts: a job's name with the headline of the block that holds its runs or of the box
/// that says how its last run failed, or the panel's notice that automatic runs are not working.
public struct Alert: Equatable, Sendable {
    /// One for each blocked, failed, or timed-out run, and always the same one for automatic runs, so that macOS
    /// replaces an older notification about automatic runs instead of adding one.
    public let id: String
    public let title: String
    public let body: String

    public init(id: String, title: String, body: String) {
        self.id = id
        self.title = title
        self.body = body
    }
}

/// What to post after a reload, and why the app could not keep what it told.
public struct News: Equatable, Sendable {
    public var alerts: [Alert]
    public var problem: String?

    public init(alerts: [Alert], problem: String? = nil) {
        self.alerts = alerts
        self.problem = problem
    }
}

/// Decides at each reload what the app tells the person, once each: a run that blocked a job, a run that failed or
/// timed out, and automatic runs that stopped working. It keeps what it told about one jugi home in `told.json`, so that
/// it tells nothing twice, also after the app starts again.
public struct Teller: Sendable {
    /// How long automatic runs must not work while the Mac is awake before the app tells. Right after the Mac wakes or
    /// starts, the notice says that they are not working until the first check runs, a few seconds later.
    public static let grace: Duration = .seconds(120)

    private let file: URL
    private let home: String
    private var told: Told
    /// What `told.json` holds for this home.
    private var kept: Told
    /// The last write of `told.json` failed. The app tries again at each reload and says so only once.
    private var keepFailed = false
    /// When the notice began to say that automatic runs are not working, in the time that the Mac was awake.
    private var notWorkingSince: SuspendingClock.Instant?

    /// Reads what the app told about `home`. A record about another home counts for nothing.
    public init(files: MenuFiles, home: URL) {
        file = files.told
        self.home = home.path
        told = Told(file, home: self.home)
        kept = told
    }

    /// What to post for `snapshot`: each blocked run and each failed or timed-out run that the app has not told about,
    /// and once that automatic runs are not working, after the notice has said so for `grace`, until a snapshot shows
    /// them working. `schedulerKnown` is false until launchd has answered, while the snapshot shows no notice whatever
    /// the scheduler does. The app notes what it would tell also while `switchOn` is false, so that turning the switch
    /// on tells nothing that happened while it was off.
    public mutating func news(in snapshot: Snapshot, schedulerKnown: Bool, awake: SuspendingClock.Instant, switchOn: Bool) -> News {
        var alerts: [Alert] = []
        func tell(_ row: Row, _ text: BlockText, noted: inout [JobID: RunID]) {
            guard noted[row.id] != text.run else { return }
            noted[row.id] = text.run
            alerts.append(Alert(id: "\(row.id.rawValue)/\(text.run.rawValue)", title: row.name, body: text.headline))
        }
        for row in snapshot.rows {
            if let block = row.block { tell(row, block, noted: &told.blocked) }
            if row.mark == .failed, let box = row.lastRun { tell(row, box.text, noted: &told.failed) }
        }
        if schedulerKnown {
            if let notice = snapshot.notice, notice.kind == .broken {
                let since = notWorkingSince ?? awake
                notWorkingSince = since
                if !told.stopped, since.duration(to: awake) >= Self.grace {
                    told.stopped = true
                    alerts.append(Alert(id: "automatic-runs", title: notice.title, body: notice.lines.joined(separator: "\n")))
                }
            } else {
                notWorkingSince = nil
                if snapshot.notice == nil { told.stopped = false }
            }
        }
        var problem: String?
        if told != kept {
            do {
                try told.write(to: file, home: home)
                kept = told
                keepFailed = false
            } catch {
                if !keepFailed {
                    problem = "jugi could not note which notifications it posted in \(file.path), so it may post them again after it starts again: "
                        + error.localizedDescription
                }
                keepFailed = true
            }
        }
        return News(alerts: switchOn ? alerts : [], problem: problem)
    }
}

/// What the app told the person about one jugi home.
private struct Told: Equatable {
    /// For each job, the blocked run that the app told about last.
    var blocked: [JobID: RunID] = [:]
    /// For each job, the failed or timed-out run that the app told about last.
    var failed: [JobID: RunID] = [:]
    /// The app told that automatic runs are not working, and they have not worked since.
    var stopped = false

    /// What `file` holds when it is about `home`, and otherwise nothing. A file written before the app told about
    /// failed runs has no `failed`.
    init(_ file: URL, home: String) {
        guard let data = try? Data(contentsOf: file), let record = try? JSONDecoder().decode(Record.self, from: data), record.home == home
        else { return }
        stopped = record.stopped
        blocked = Self.runs(record.blocked)
        failed = Self.runs(record.failed ?? [:])
    }

    func write(to file: URL, home: String) throws {
        let json = JSONValue.object([
            ("home", .string(home)), ("blocked", Self.json(blocked)), ("failed", Self.json(failed)), ("stopped", .bool(stopped)),
        ])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((json.serialized(expandedLevels: 1) + "\n").utf8).write(to: file, options: .atomic)
    }

    private static func runs(_ record: [String: String]) -> [JobID: RunID] {
        var runs: [JobID: RunID] = [:]
        for (job, run) in record {
            if let job = try? JobID(job), let run = RunID(run) { runs[job] = run }
        }
        return runs
    }

    private static func json(_ runs: [JobID: RunID]) -> JSONValue {
        .object(runs.sorted { $0.key < $1.key }.map { ($0.key.rawValue, .string($0.value.rawValue)) })
    }

    private struct Record: Decodable {
        let home: String
        let blocked: [String: String]
        let failed: [String: String]?
        let stopped: Bool
    }
}

/// The app's own files, in `Library/Application Support/io.github.dc7303.jugi.menu` under the user's home. That home
/// is the folder that CFFIXED_USER_HOME names during a test, where macOS would keep the app's preferences in the real one.
public struct MenuFiles: Sendable {
    public let folder: URL

    public init(userHome: URL) {
        folder = userHome.appending(path: "Library/Application Support/io.github.dc7303.jugi.menu", directoryHint: .isDirectory)
    }

    /// What the app told about the jugi home that it reads.
    var told: URL { folder.appending(component: "told.json") }

    /// `off` when the person turned notifications off. Without the file they are on.
    var notifications: URL { folder.appending(component: "notifications") }

    /// The switch for notifications, which is on unless the `notifications` file says `off`.
    public func notificationsAreOn() -> Bool {
        (try? String(contentsOf: notifications, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) != "off"
    }

    public func turnNotifications(_ on: Bool) throws(StartError) {
        let files = FileManager.default
        do {
            if on {
                if files.fileExists(atPath: notifications.path) { try files.removeItem(at: notifications) }
            } else {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("off\n".utf8).write(to: notifications, options: .atomic)
            }
        } catch {
            throw StartError("jugi could not turn notifications \(on ? "on" : "off"): \(error.localizedDescription)")
        }
    }
}

/// What macOS allows: `notAsked` until the person has answered macOS's question.
public enum NotificationPermission: String, Sendable {
    case notAsked
    case allowed
    case refused
}

/// macOS's notification center, which tests and the state file aid replace with one that records what it would post.
public protocol Notifier: Sendable {
    func permission() async -> NotificationPermission
    /// Asks the person whether jugi may post notifications, and says whether they allowed it.
    func ask() async throws -> Bool
    func post(_ alert: Alert) async throws
}

extension Notifier {
    /// Posts `alerts` when macOS allows it, and asks the person first when macOS has not asked them yet, so that macOS
    /// asks once, the first time the app has something to tell. Returns why it could not post, for the banner.
    public func deliver(_ alerts: [Alert]) async -> String? {
        guard !alerts.isEmpty else { return nil }
        do {
            var permission = await permission()
            if permission == .notAsked { permission = try await ask() ? .allowed : .refused }
            guard permission == .allowed else { return nil }
            for alert in alerts { try await post(alert) }
            return nil
        } catch {
            return "macOS did not show jugi's notification: \(error.localizedDescription)"
        }
    }
}
