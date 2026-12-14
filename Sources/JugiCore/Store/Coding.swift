import Foundation

// The JSON forms here are the contract with people who edit the files and scripts that read them.
// Keys are written in a fixed order and every key is always present.

extension Job {
    public var json: JSONValue {
        .object([
            ("schemaVersion", .int(currentSchemaVersion)),
            ("id", .string(id.rawValue)),
            ("name", .string(settings.name)),
            ("enabled", .bool(enabled)),
            ("schedule", .string(settings.schedule.expression)),
            ("agent", .string(settings.agent.rawValue)),
            ("model", .optional(settings.model)),
            ("effort", .optional(settings.effort)),
            ("cwd", .string(settings.cwd)),
            ("env", .object(settings.env.sorted { $0.key < $1.key }.map { ($0.key, .string($0.value)) })),
            ("permission", .optional(settings.permission)),
            ("extraArgs", .array(settings.extraArgs.map { .string($0) })),
            ("precheck", .optional(settings.precheck)),
            ("timeoutMinutes", .int(settings.timeoutMinutes)),
            ("catchUpMinutes", .int(settings.catchUpMinutes)),
            ("historyDays", .int(settings.historyDays)),
            ("logDays", .int(settings.logDays)),
            ("armedAt", .date(armedAt)),
        ])
    }
}

extension Job: Decodable {
    private enum Key: String, CodingKey {
        case schemaVersion, id, name, enabled, schedule, agent, model, effort, cwd, env, permission, extraArgs, precheck
        case timeoutMinutes, catchUpMinutes, historyDays, logDays, armedAt
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        try checkSchemaVersion(fields.decodeWholeNumber(.schemaVersion, use: schemaVersionRule))
        var settings = try JobSettings(
            name: fields.decode(String.self, forKey: .name),
            schedule: fields.decode(.schedule) { try CronSchedule($0) },
            cwd: fields.decode(String.self, forKey: .cwd)
        )
        settings.agent = try fields.decode(.agent) { try Agent(parsing: $0) }
        settings.model = try fields.decode(String?.self, forKey: .model)
        settings.effort = try fields.decode(String?.self, forKey: .effort)
        settings.env = try fields.decode([String: String].self, forKey: .env)
        settings.permission = try fields.decode(String?.self, forKey: .permission)
        settings.extraArgs = try fields.decode([String].self, forKey: .extraArgs)
        settings.precheck = try fields.decode(String?.self, forKey: .precheck)
        settings.timeoutMinutes = try fields.decodeWholeNumber(.timeoutMinutes, use: atLeastOne)
        settings.catchUpMinutes = try fields.decodeWholeNumber(.catchUpMinutes, use: atLeastOne)
        settings.historyDays = try fields.decodeWholeNumber(.historyDays, use: atLeastOne)
        // A job written before logDays existed has no such key.
        if fields.contains(.logDays) { settings.logDays = try fields.decodeWholeNumber(.logDays, use: atLeastOne) }
        try self.init(
            id: fields.decode(.id) { try JobID($0) },
            enabled: fields.decode(Bool.self, forKey: .enabled),
            armedAt: fields.decodeDate(.armedAt),
            settings: settings.checked()
        )
    }
}

extension Run {
    public var json: JSONValue {
        let scheduledFor: Date? = if case .scheduled(let fireTime) = trigger { fireTime } else { nil }
        return .object([
            ("schemaVersion", .int(currentSchemaVersion)),
            ("id", .string(id.rawValue)),
            ("jobId", .string(jobID.rawValue)),
            ("trigger", .string(scheduledFor == nil ? "manual" : "scheduled")),
            ("scheduledFor", .date(scheduledFor)),
            ("startedAt", .date(startedAt)),
            ("endedAt", .date(ending?.at)),
            ("pid", .optional(pid)),
            ("outcome", ending?.outcome.json ?? .null),
            ("agent", .string(agent.rawValue)),
            ("model", .optional(model)),
            ("effort", .optional(effort)),
            ("sessionId", .optional(sessionID)),
            ("costUSD", .optional(costUSD)),
            ("tokens", tokens?.json ?? .null),
        ])
    }
}

extension Run: Decodable {
    private enum Key: String, CodingKey {
        case schemaVersion, id, jobId, trigger, scheduledFor, startedAt, endedAt, pid, outcome, agent, model, effort
        case sessionId, costUSD, tokens
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        try checkSchemaVersion(fields.decodeWholeNumber(.schemaVersion, use: schemaVersionRule))
        let scheduledFor = try fields.decodeDateOrNull(.scheduledFor)
        let trigger: Trigger
        switch try fields.decode(String.self, forKey: .trigger) {
        case "scheduled":
            guard let scheduledFor else { throw fields.invalid(.scheduledFor, "A scheduled run needs the time it was scheduled for.") }
            trigger = .scheduled(for: scheduledFor)
        case "manual":
            guard scheduledFor == nil else { throw fields.invalid(.scheduledFor, "A manual run has no scheduled time, so this must be null.") }
            trigger = .manual
        case let other:
            throw fields.invalid(.trigger, "'\(other)' is not a trigger. Use scheduled or manual.")
        }
        let ending: Ending?
        switch try (fields.decodeDateOrNull(.endedAt), fields.decode(Outcome?.self, forKey: .outcome)) {
        case (nil, nil): ending = nil
        case let (endedAt?, outcome?): ending = Ending(at: endedAt, outcome: outcome)
        default: throw fields.invalid(.outcome, "endedAt and outcome must both be null while the run is going, and both be set after it ends.")
        }
        try self.init(
            id: fields.decode(.id) { raw in
                guard let id = RunID(raw) else { throw Invalid("'\(raw)' is not a run id.") }
                return id
            },
            jobID: fields.decode(.jobId) { try JobID($0) },
            trigger: trigger,
            startedAt: fields.decodeDate(.startedAt),
            ending: ending,
            pid: fields.decodeWholeNumberOrNull(.pid),
            agent: fields.decode(.agent) { try Agent(parsing: $0) },
            model: fields.decode(String?.self, forKey: .model),
            effort: fields.decode(String?.self, forKey: .effort),
            sessionID: fields.decode(String?.self, forKey: .sessionId),
            costUSD: fields.decodeNumberOrNull(.costUSD),
            tokens: fields.decodeIfPresent(TokenUsage.self, forKey: .tokens)
        )
    }
}

extension TokenUsage: Decodable {
    private enum Key: String, CodingKey {
        case input, cacheRead, cacheWrite, output, reasoning
    }

    public var json: JSONValue {
        .object([
            ("input", .int(input)), ("cacheRead", .int(cacheRead)), ("cacheWrite", .int(cacheWrite)), ("output", .int(output)),
            ("reasoning", reasoning.map { .int($0) } ?? .null),
        ])
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        try self.init(
            input: fields.decodeCount(.input),
            cacheRead: fields.decodeCount(.cacheRead),
            cacheWrite: fields.decodeCount(.cacheWrite),
            output: fields.decodeCount(.output),
            reasoning: fields.decodeNil(forKey: .reasoning) ? nil : fields.decodeCount(.reasoning)
        )
    }
}

extension Outcome {
    public var json: JSONValue {
        switch self {
        case .succeeded(let summary):
            .object([("kind", .string("succeeded")), ("summary", .string(summary))])
        case .blocked(let block):
            .object([("kind", .string("blocked"))] + block.jsonFields)
        case .failed(let exitCode, let message):
            .object([("kind", .string("failed")), ("exitCode", .optional(exitCode)), ("message", .string(message))])
        case .timedOut:
            .object([("kind", .string("timedOut"))])
        case .skipped(let reason):
            .object([("kind", .string("skipped")), ("reason", .string(reason.rawValue))])
        }
    }
}

extension Block {
    /// `fix` is null when jugi has nothing to say.
    var jsonFields: [(key: String, value: JSONValue)] {
        [("reason", .string(reason.rawValue)), ("on", .string(on)), ("detail", .string(detail)), ("fix", .optional(fix))]
    }
}

extension Outcome: Decodable {
    private enum Key: String, CodingKey {
        case kind, summary, reason, on, detail, fix, exitCode, message
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        switch try fields.decode(String.self, forKey: .kind) {
        case "succeeded":
            self = try .succeeded(summary: fields.decode(String.self, forKey: .summary))
        case "blocked":
            let reason = try fields.decode(.reason) { raw in
                guard let reason = BlockReason(rawValue: raw) else {
                    throw Invalid("'\(raw)' is not a block reason. Use \(BlockReason.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                return reason
            }
            let on = try fields.decode(String.self, forKey: .on)
            self = try .blocked(Block(
                reason: reason,
                // A run.json written before a block on the agent's own login went on the agent's name holds the name
                // of the login. It reads as the agent's name, so old and new blocks print alike.
                on: reason == .authentication ? ["Claude Code login": "Claude Code", "Codex login": "Codex"][on] ?? on : on,
                detail: fields.decode(String.self, forKey: .detail),
                // A run.json written before blocks had a fix has no such key.
                fix: fields.decodeIfPresent(String.self, forKey: .fix)
            ))
        case "failed":
            self = try .failed(exitCode: fields.decodeWholeNumberOrNull(.exitCode), message: fields.decode(String.self, forKey: .message))
        case "timedOut":
            self = .timedOut
        case "skipped":
            self = try .skipped(fields.decode(.reason) { raw in
                guard let reason = SkipReason(rawValue: raw) else {
                    throw Invalid("'\(raw)' is not a skip reason. Use \(SkipReason.allCases.map(\.rawValue).joined(separator: " or ")).")
                }
                return reason
            })
        case let kind:
            throw fields.invalid(.kind, "'\(kind)' is not an outcome kind. Use succeeded, blocked, failed, timedOut, or skipped.")
        }
    }
}

extension JobStatus {
    public var json: JSONValue {
        switch self {
        case .running(let run):
            .object([("kind", .string("running")), ("runId", .string(run.id.rawValue)), ("startedAt", .date(run.startedAt))])
        case .paused(let last):
            .object([("kind", .string("paused")), ("lastRun", last?.json ?? .null)])
        case .needsAttention(let runID, let block, let endedAt):
            .object([("kind", .string("needsAttention")), ("runId", .string(runID.rawValue)), ("endedAt", .date(endedAt))] + block.jsonFields)
        case .idle(let last, let nextFire):
            .object([
                ("kind", .string("idle")),
                ("nextFireAt", .date(nextFire)),
                ("lastRun", last?.json ?? .null),
            ])
        }
    }
}

extension LastRun {
    fileprivate var json: JSONValue {
        .object([("id", .string(runID.rawValue)), ("endedAt", .date(endedAt)), ("outcome", outcome.json)])
    }
}

struct NewerSchemaVersion: Error {
    let version: Int
}

struct Invalid: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// What an out-of-range number should be instead, as the rules after decoding state it: `checkSchemaVersion`, and
/// `JobSettings.checked()` for the three numbers of a job.
private let schemaVersionRule = "\(currentSchemaVersion)"
private let atLeastOne = "a whole number from 1 to \(Int.max)"

private func checkSchemaVersion(_ version: Int) throws {
    guard version <= currentSchemaVersion else { throw NewerSchemaVersion(version: version) }
    guard version >= 1 else { throw Invalid("schemaVersion \(version) is not a version. Use \(currentSchemaVersion).") }
}

extension KeyedDecodingContainer {
    fileprivate func decode<T>(_ key: Key, parsing parse: (String) throws -> T) throws -> T {
        let raw = try decode(String.self, forKey: key)
        do {
            return try parse(raw)
        } catch {
            throw invalid(key, "\(error)")
        }
    }

    fileprivate func decodeDate(_ key: Key) throws -> Date {
        try decode(key) { raw in
            guard let date = try? isoDate.parse(raw) else {
                throw Invalid("'\(raw)' is not an ISO 8601 time, such as 2026-12-08T09:00:00Z.")
            }
            return date
        }
    }

    fileprivate func decodeDateOrNull(_ key: Key) throws -> Date? {
        try decodeNil(forKey: key) ? nil : decodeDate(key)
    }

    /// `rule` is what the error tells a person to use instead of a number that does not fit `T`.
    fileprivate func decodeWholeNumber<T: FixedWidthInteger & Decodable>(_ key: Key, use rule: String? = nil) throws -> T {
        try decodeNumber(key, range: rule ?? "a whole number from \(T.min) to \(T.max)")
    }

    fileprivate func decodeWholeNumberOrNull<T: FixedWidthInteger & Decodable>(_ key: Key) throws -> T? {
        try decodeNil(forKey: key) ? nil : decodeWholeNumber(key)
    }

    fileprivate func decodeCount(_ key: Key) throws -> Int {
        let range = "a whole number from 0 to \(Int.max)"
        let count: Int = try decodeWholeNumber(key, use: range)
        guard count >= 0 else { throw invalid(key, "The number is out of range. Use \(range).") }
        return count
    }

    fileprivate func decodeNumberOrNull(_ key: Key) throws -> Double? {
        let limit = Double.greatestFiniteMagnitude
        return try decodeNil(forKey: key) ? nil : decodeNumber(key, range: "a number from \(-limit) to \(limit)")
    }

    /// For a number that does not fit `T`, JSONDecoder throws an error of its own that is not a DecodingError,
    /// and `JSONDecoder.decode` then reports it as invalid JSON without the key.
    private func decodeNumber<T: Decodable>(_ key: Key, range: String) throws -> T {
        do {
            return try decode(T.self, forKey: key)
        } catch let error as DecodingError {
            throw error
        } catch {
            if T.self != Double.self, let number = try? decode(Double.self, forKey: key), number.rounded() != number {
                throw DecodingError.typeMismatch(T.self, .init(codingPath: codingPath + [key], debugDescription: "not a whole number"))
            }
            throw invalid(key, "The number is out of range. Use \(range).")
        }
    }

    fileprivate func invalid(_ key: Key, _ problem: String) -> DecodingError {
        .dataCorruptedError(forKey: key, in: self, debugDescription: problem)
    }
}

extension DecodingError {
    /// One sentence that names the key, for people who edit the files by hand.
    var problem: String {
        switch self {
        case .keyNotFound(let key, let context):
            "The key \(keyPath(context.codingPath + [key])) is missing."
        case .valueNotFound(_, let context):
            "\(keyPath(context.codingPath)) is null, but it needs a value."
        case .typeMismatch(let type, let context):
            "\(keyPath(context.codingPath)) should be \(describe(type))."
        case .dataCorrupted(let context) where context.codingPath.isEmpty:
            "It is not valid JSON."
        case .dataCorrupted(let context):
            "\(keyPath(context.codingPath)): \(context.debugDescription)"
        @unknown default:
            "\(self)"
        }
    }

    private func keyPath(_ path: [any CodingKey]) -> String {
        "'" + path.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".") + "'"
    }

    private func describe(_ type: Any.Type) -> String {
        switch type {
        case is String.Type: "a string"
        case is Int.Type, is Int32.Type: "a whole number"
        case is Double.Type: "a number"
        case is Bool.Type: "true or false"
        case is [String].Type: "a list of strings"
        case is [String: String].Type: "an object of strings"
        default: "\(type)"
        }
    }
}
