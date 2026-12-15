import Foundation

/// A run folder name. It starts with a UTC time, so sorting ids sorts runs by time.
public struct RunID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: String

    /// nil unless `rawValue` is eight digits, T, six digits, Z, a hyphen, and lowercase letters or digits.
    public init?(_ rawValue: String) {
        let bytes = Array(rawValue.utf8)
        guard bytes.count >= 18, bytes[..<8].allSatisfy(\.isDigit), bytes[8] == UInt8(ascii: "T"),
              bytes[9..<15].allSatisfy(\.isDigit), bytes[15] == UInt8(ascii: "Z"), bytes[16] == UInt8(ascii: "-"),
              bytes[17...].allSatisfy({ $0.isDigit || $0.isLowercase })
        else { return nil }
        self.rawValue = rawValue
    }

    /// Derived only from the fire time, so two attempts to start the same fire claim the same folder.
    public static func scheduled(for fireTime: Date) -> RunID {
        RunID(trusted: "\(compactUTC.format(fireTime))-s")
    }

    public static func manual(startedAt: Date) -> RunID {
        var generator = SystemRandomNumberGenerator()
        return manual(startedAt: startedAt, using: &generator)
    }

    public static func manual(startedAt: Date, using generator: inout some RandomNumberGenerator) -> RunID {
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        let suffix = String((0..<4).map { _ in alphabet.randomElement(using: &generator)! })
        return RunID(trusted: "\(compactUTC.format(startedAt))-\(suffix)")
    }

    private init(trusted rawValue: String) { self.rawValue = rawValue }

    public var description: String { rawValue }

    public static func < (lhs: RunID, rhs: RunID) -> Bool { lhs.rawValue < rhs.rawValue }

    private static let compactUTC = Date.ISO8601FormatStyle(
        dateSeparator: .omitted, dateTimeSeparator: .standard, timeSeparator: .omitted, timeZone: .gmt
    )
}

public enum Trigger: Equatable, Sendable {
    case scheduled(for: Date)
    case manual
}

public struct Block: Equatable, Sendable {
    /// The `on` of a block whose agent named no platform.
    public static let unknownPlatform = "unknown"

    public var reason: BlockReason
    /// The platform or tool that blocked the run, such as "GitHub CLI".
    public var on: String
    /// What happened, in the words of the agent or of the step that blocked the run.
    public var detail: String
    /// What a person can change so that the next run gets past the block. jugi writes it, never the agent, and only
    /// when it knows the answer.
    public var fix: String?

    public init(reason: BlockReason, on: String, detail: String, fix: String? = nil) {
        self.reason = reason
        self.on = on
        self.detail = detail
        self.fix = fix
    }
}

public enum BlockReason: String, CaseIterable, Sendable {
    case authentication
    case permission
    case precheck
    case other
}

public enum SkipReason: String, CaseIterable, Sendable {
    /// An earlier run of the job still held the lock.
    case overlap
    /// A scheduled run found that a newer run of the job had already run.
    case stale
}

public enum Outcome: Equatable, Sendable {
    case succeeded(summary: String)
    case blocked(Block)
    case failed(exitCode: Int32?, message: String)
    case timedOut
    case skipped(SkipReason)

    /// What status reports for a run that has no outcome while nothing holds the job lock.
    public static let interrupted = Outcome.failed(exitCode: nil, message: "the run stopped without recording an outcome")
}

public struct Run: Equatable, Sendable {
    public struct Ending: Equatable, Sendable {
        public var at: Date
        /// Holds no control character, whoever built it: every outcome that a run records or reads passes through here.
        public var outcome: Outcome {
            didSet { outcome = outcome.plain }
        }

        public init(at: Date, outcome: Outcome) {
            self.at = at
            self.outcome = outcome.plain
        }
    }

    public let id: RunID
    public let jobID: JobID
    public var trigger: Trigger
    public var startedAt: Date
    /// nil while the run is in progress.
    public var ending: Ending?
    public var pid: Int32?
    public var agent: Agent
    public var model: String?
    public var effort: String?
    public var sessionID: String?
    public var costUSD: Double?
    /// nil when the agent reported none.
    public var tokens: TokenUsage?

    public init(
        id: RunID,
        jobID: JobID,
        trigger: Trigger,
        startedAt: Date,
        ending: Ending? = nil,
        pid: Int32? = nil,
        agent: Agent,
        model: String? = nil,
        effort: String? = nil,
        sessionID: String? = nil,
        costUSD: Double? = nil,
        tokens: TokenUsage? = nil
    ) {
        self.id = id
        self.jobID = jobID
        self.trigger = trigger
        self.startedAt = startedAt
        self.ending = ending
        self.pid = pid
        self.agent = agent
        self.model = model
        self.effort = effort
        self.sessionID = sessionID
        self.costUSD = costUSD
        self.tokens = tokens
    }

    public var outcome: Outcome? { ending?.outcome }
    public var endedAt: Date? { ending?.at }
}

/// The tokens that the agent of one run reported. Each field means the same for every agent, and no token counts in two
/// of `input`, `cacheRead`, `cacheWrite`, and `output`, so `total` is every token of the calls that the agent counted:
/// every model call of a Claude Code run, and the calls of a Codex run's own thread, without the agents it spawns.
public struct TokenUsage: Equatable, Sendable {
    /// Input tokens that were neither read from the agent's prompt cache nor written to it.
    public var input: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    /// Output tokens, reasoning included.
    public var output: Int
    /// The reasoning tokens among `output`. nil when the agent did not count them apart.
    public var reasoning: Int?

    public init(input: Int, cacheRead: Int, cacheWrite: Int, output: Int, reasoning: Int? = nil) {
        self.input = input
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.output = output
        self.reasoning = reasoning
    }

    public var total: Int { [cacheRead, cacheWrite, output].reduce(input, saturatingSum) }

    /// The reasoning of the two is known only when both counted it.
    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(
            input: saturatingSum(lhs.input, rhs.input), cacheRead: saturatingSum(lhs.cacheRead, rhs.cacheRead),
            cacheWrite: saturatingSum(lhs.cacheWrite, rhs.cacheWrite), output: saturatingSum(lhs.output, rhs.output),
            reasoning: lhs.reasoning.flatMap { left in rhs.reasoning.map { saturatingSum(left, $0) } }
        )
    }
}

private func saturatingSum(_ lhs: Int, _ rhs: Int) -> Int {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? .max : sum
}

/// A cost to 9 decimal places, enough for the median of two costs of the 8 that Claude Code reports, so that a sum or a
/// median prints as the decimal that a person would write: 0.48 for 0.4 and 0.08, not 0.48000000000000004.
private func decimal(_ usd: Double) -> Double {
    let nanos = (usd * 1e9).rounded()
    return nanos.isFinite ? nanos / 1e9 : usd
}

extension RunID {
    /// The id up to its suffix: the UTC second of a manual run's claim, or a scheduled run's fire time. It has a fixed
    /// width, so comparing two of them compares the times.
    var timeText: Substring { rawValue.prefix { $0 != "-" } }

    /// Whether the time in the id is at or after `time`, read to the second.
    public func isAtOrAfter(_ time: Date) -> Bool {
        timeText >= RunID.scheduled(for: time).timeText
    }
}

public struct RunStatistics: Equatable, Sendable {
    public struct Folder: Equatable, Sendable {
        public var id: RunID
        /// nil when the folder has no run.json, as a claim whose run never started has none, or when it cannot be read.
        public var run: Run?
        /// Whether the folder holds command.json, which jugi writes just before it starts the agent or the command, or
        /// its mark.
        public var agentStarted: Bool
        /// The disk that the folder takes, as du counts it.
        public var bytes: Int

        public init(id: RunID, run: Run?, agentStarted: Bool, bytes: Int) {
            self.id = id
            self.run = run
            self.agentStarted = agentStarted
            self.bytes = bytes
        }
    }

    public struct Outcomes: Equatable, Sendable {
        public var succeeded: Int
        public var blocked: Int
        public var failed: Int
        public var timedOut: Int
        public var skipped: Int
        public var running: Int

        public init(succeeded: Int = 0, blocked: Int = 0, failed: Int = 0, timedOut: Int = 0, skipped: Int = 0, running: Int = 0) {
            self.succeeded = succeeded
            self.blocked = blocked
            self.failed = failed
            self.timedOut = timedOut
            self.skipped = skipped
            self.running = running
        }
    }

    /// The median of one value of each of some runs, and the largest value with the newest run that has it.
    public struct Spread<Value: Comparable & Sendable>: Equatable, Sendable {
        public var runs: Int
        public var typical: Value
        public var most: Value
        public var mostRun: RunID

        public init(runs: Int, typical: Value, most: Value, mostRun: RunID) {
            self.runs = runs
            self.typical = typical
            self.most = most
            self.mostRun = mostRun
        }

        init?(_ values: [(run: RunID, value: Value)], middle: (Value, Value) -> Value) {
            guard let most = values.max(by: { ($0.value, $0.run) < ($1.value, $1.run) }) else { return nil }
            let sorted = values.map(\.value).sorted()
            let half = sorted.count / 2
            let typical = sorted.count.isMultiple(of: 2) ? middle(sorted[half - 1], sorted[half]) : sorted[half]
            self.init(runs: values.count, typical: typical, most: most.value, mostRun: most.run)
        }
    }

    /// The runs with a run.json that could be read. A folder without one counts only toward the disk.
    public var runs: Int
    public var outcomes: Outcomes
    /// How long the runs took, in seconds, that ended after their agent started.
    public var seconds: Spread<Int>?
    /// The total tokens of each run that reported them.
    public var tokens: Spread<Int>?
    public var tokenTotal: TokenUsage?
    /// The runs whose agent started and that recorded no tokens, but for the run that is going. A command job's runs
    /// have no agent to report tokens, so they never count.
    public var unreportedTokens: Int
    public var cost: Spread<Double>?
    public var costTotal: Double?
    public var disk: Spread<Int>?
    public var diskTotal: Int

    /// `going` is the run that the job's status finds going. Any other run without an ending stopped without one.
    public init(folders: [Folder], going: RunID?) {
        var outcomes = Outcomes()
        var seconds: [(run: RunID, value: Int)] = []
        var tokens: [(run: RunID, value: Int)] = []
        var tokenTotal: TokenUsage?
        var unreportedTokens = 0
        var cost: [(run: RunID, value: Double)] = []
        for folder in folders {
            guard let run = folder.run else { continue }
            switch run.outcome {
            case .succeeded?: outcomes.succeeded += 1
            case .blocked?: outcomes.blocked += 1
            case .failed?: outcomes.failed += 1
            case .timedOut?: outcomes.timedOut += 1
            case .skipped?: outcomes.skipped += 1
            case nil where run.id == going: outcomes.running += 1
            case nil: outcomes.failed += 1
            }
            if let usage = run.tokens {
                tokens.append((run.id, usage.total))
                tokenTotal = tokenTotal.map { $0 + usage } ?? usage
            }
            if let costUSD = run.costUSD { cost.append((run.id, costUSD)) }
            guard folder.agentStarted else { continue }
            if run.tokens == nil && run.id != going && run.agent != .command { unreportedTokens += 1 }
            guard let endedAt = run.endedAt else { continue }
            seconds.append((run.id, max(0, Int(endedAt.timeIntervalSince(run.startedAt)))))
        }
        runs = folders.count { $0.run != nil }
        self.outcomes = outcomes
        self.seconds = Spread(seconds) { $0 + ($1 - $0) / 2 }
        self.tokens = Spread(tokens) { $0 + ($1 - $0) / 2 }
        self.tokenTotal = tokenTotal
        self.unreportedTokens = unreportedTokens
        self.cost = Spread(cost) { decimal(($0 + $1) / 2) }
        // Each partial sum is rounded, because the error of a long sum of Doubles reaches the ninth place.
        costTotal = cost.isEmpty ? nil : cost.reduce(0) { decimal($0 + $1.value) }
        disk = Spread(folders.map { ($0.id, $0.bytes) }) { $0 + ($1 - $0) / 2 }
        diskTotal = folders.reduce(0) { saturatingSum($0, $1.bytes) }
    }
}
