import JugiCore

public struct Snapshot: Equatable, Sendable {
    public var look: IconLook
    public var notice: Notice?
    /// The jobs that need attention, which show at the top while they do, whatever their place in the arrangement.
    public var pinned: [Row]
    /// The other jobs above the first heading.
    public var loose: [Row]
    public var groups: [RowGroup]
    /// The person's arrangement with every job of the panel where the panel shows it. A change starts from it, so that
    /// the change keeps the rest of what the person sees.
    public var arrangement: Arrangement
    public var problems: [String]
    public var emptyMessage: String?
    public var terminals: Terminals

    /// Every job's row in the panel's order.
    public var rows: [Row] { pinned + loose + groups.flatMap(\.rows) }

    public init(
        look: IconLook, notice: Notice?, pinned: [Row], loose: [Row], groups: [RowGroup], arrangement: Arrangement,
        problems: [String], emptyMessage: String?, terminals: Terminals
    ) {
        self.look = look
        self.notice = notice
        self.pinned = pinned
        self.loose = loose
        self.groups = groups
        self.arrangement = arrangement
        self.problems = problems
        self.emptyMessage = emptyMessage
        self.terminals = terminals
    }
}

/// A heading with the rows that show under it. The rows of its jobs that need attention show at the top instead.
public struct RowGroup: Identifiable, Equatable, Sendable {
    public var id: HeadingID
    public var name: String
    public var rows: [Row]

    public init(id: HeadingID, name: String, rows: [Row]) {
        self.id = id
        self.name = name
        self.rows = rows
    }
}

public enum IconLook: String, CaseIterable, Sendable {
    case normal
    case running
    case attention
}

public struct Notice: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case off
        case broken
    }

    public var kind: Kind
    public var title: String
    public var lines: [String]
    /// The fixes of `jugi scheduler status` that the action does not carry out, in its words.
    public var fix: String?
    /// The button that runs `jugi scheduler on`, when that fixes a problem.
    public var actionTitle: String?

    public init(kind: Kind, title: String, lines: [String], fix: String? = nil, actionTitle: String?) {
        self.kind = kind
        self.title = title
        self.lines = lines
        self.fix = fix
        self.actionTitle = actionTitle
    }
}

public struct Row: Identifiable, Equatable, Sendable {
    public var id: JobID
    public var name: String
    public var mark: Mark
    public var line: String
    public var block: BlockText?
    /// What went wrong in the last run that `line` names. A job that needs attention has `block` instead.
    public var lastRun: LastRunText?
    public var newestRunNotSkipped: RunID?
    public var newestRunWithSession: RunID?
    public var actions: [RowAction]

    public init(
        id: JobID, name: String, mark: Mark, line: String, block: BlockText?, newestRunNotSkipped: RunID?,
        newestRunWithSession: RunID?, actions: [RowAction], lastRun: LastRunText? = nil
    ) {
        self.id = id
        self.name = name
        self.mark = mark
        self.line = line
        self.block = block
        self.lastRun = lastRun
        self.newestRunNotSkipped = newestRunNotSkipped
        self.newestRunWithSession = newestRunWithSession
        self.actions = actions
    }
}

/// The box that Show what went wrong opens in a row.
public struct LastRunText: Equatable, Sendable {
    public var text: BlockText
    /// When the run ended, or when it started for a run that ended without a result.
    public var time: String
    /// Whether the row's Open last conversation and Show last run in Finder act on this run.
    public var offersConversation: Bool
    public var offersFolder: Bool
    /// After Show what went wrong, and by itself for a run that failed or timed out until Hide what went wrong.
    public var isOpen: Bool

    public init(text: BlockText, time: String, offersConversation: Bool = false, offersFolder: Bool = false, isOpen: Bool = false) {
        self.text = text
        self.time = time
        self.offersConversation = offersConversation
        self.offersFolder = offersFolder
        self.isOpen = isOpen
    }
}

/// What the person chose for a row's box of what went wrong.
public enum BoxChoice: Equatable, Sendable {
    /// Show what went wrong.
    case shown
    /// Hide what went wrong on the box of this run.
    case hidden(RunID)
}

public enum Mark: String, CaseIterable, Sendable {
    case attention
    case running
    case idle
    /// The last run of an idle job failed or timed out, and it counts. Its runs are not on hold.
    case failed
    case paused
}

public struct BlockText: Equatable, Sendable {
    public var headline: String
    public var explanation: String
    /// What jugi says to change so that the next run gets past the block, as `jugi show` prints it after the explanation.
    public var fix: String?
    /// The precheck command that the open row shows, when a precheck blocked the job: the one that ran, or, when the
    /// run's record does not hold that one whole, the one in the job's settings now, which `commandIsCurrent` says.
    public var command: String?
    public var commandIsCurrent: Bool
    public var run: RunID

    public init(
        headline: String, explanation: String, fix: String? = nil, command: String? = nil, commandIsCurrent: Bool = false, run: RunID
    ) {
        self.headline = headline
        self.explanation = explanation
        self.fix = fix
        self.command = command
        self.commandIsCurrent = commandIsCurrent
        self.run = run
    }
}

public enum RowAction: String, CaseIterable, Sendable {
    case runNow
    case stopRun
    case pause
    case resume
    case edit
    case openConversation
    case copyCommand
    case showRunFolder
    case showWhatWentWrong
    case hideWhatWentWrong
    case delete

    /// What the menu says, where `opener` is the name of the app that opens conversations.
    public func title(opener: String) -> String {
        switch self {
        case .runNow: "Run now"
        case .stopRun: "Stop run"
        case .pause: "Pause"
        case .resume: "Resume"
        case .edit: "Edit…"
        case .openConversation: "Open last conversation in \(opener)"
        case .copyCommand: "Copy command to open last conversation"
        case .showRunFolder: "Show last run in Finder"
        case .showWhatWentWrong: "Show what went wrong"
        case .hideWhatWentWrong: "Hide what went wrong"
        case .delete: "Delete…"
        }
    }
}

extension Snapshot {
    public var json: JSONValue {
        .object([
            ("look", .string(look.rawValue)),
            ("notice", notice.map(\.json) ?? .null),
            ("rows", .array(rows.map { $0.json(opener: terminals.opener.name) })),
            ("pinned", .array(pinned.map { .string($0.id.rawValue) })),
            ("headings", .array(groups.map(\.json))),
            ("problems", .array(problems.map(JSONValue.string))),
            ("emptyMessage", .optional(emptyMessage)),
            ("terminals", terminals.json),
        ])
    }
}

extension RowGroup {
    var json: JSONValue {
        .object([
            ("id", .string(id.rawValue)), ("name", .string(name)), ("jobs", .array(rows.map { .string($0.id.rawValue) })),
        ])
    }
}

extension Notice {
    var json: JSONValue {
        .object([
            ("kind", .string(kind.rawValue)),
            ("title", .string(title)),
            ("lines", .array(lines.map(JSONValue.string))),
            ("fix", .optional(fix)),
            ("actionTitle", .optional(actionTitle)),
        ])
    }
}

extension Row {
    func json(opener: String) -> JSONValue {
        .object([
            ("id", .string(id.rawValue)),
            ("name", .string(name)),
            ("mark", .string(mark.rawValue)),
            ("line", .string(line)),
            ("lastRun", lastRun.map(\.json) ?? .null),
            ("block", block.map(\.json) ?? .null),
            ("newestRunNotSkipped", .optional(newestRunNotSkipped?.rawValue)),
            ("newestRunWithSession", .optional(newestRunWithSession?.rawValue)),
            ("actions", .array(actions.map { .string($0.title(opener: opener)) })),
        ])
    }
}

extension BlockText {
    var json: JSONValue {
        .object([
            ("headline", .string(headline)), ("explanation", .string(explanation)), ("fix", .optional(fix)),
            ("command", .optional(command)), ("commandIsCurrent", .bool(commandIsCurrent)), ("run", .string(run.rawValue)),
        ])
    }
}

extension LastRunText {
    var json: JSONValue {
        .object([
            ("text", text.json), ("time", .string(time)), ("offersConversation", .bool(offersConversation)),
            ("offersFolder", .bool(offersFolder)), ("open", .bool(isOpen)),
        ])
    }
}
