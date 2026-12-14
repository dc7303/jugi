import Foundation

extension FireDecision {
    public var json: JSONValue {
        switch self {
        case .due(let fire): Self.object("due", fire)
        case .paused: .object([("kind", .string("paused"))])
        case .noFireTime: .object([("kind", .string("noFireTime"))])
        case .claimed(let fire): Self.object("claimed", fire)
        case .beforeArmedAt(let fire): Self.object("beforeArmedAt", fire)
        case .tooLate(let fire): Self.object("tooLate", fire)
        case .needsAttention(let fire): Self.object("needsAttention", fire)
        case .superseded(let fire, let run):
            .object([("kind", .string("superseded")), ("fireTime", .date(fire)), ("byRunId", .string(run.rawValue))])
        }
    }

    private static func object(_ kind: String, _ fire: Date) -> JSONValue {
        .object([("kind", .string(kind)), ("fireTime", .date(fire))])
    }
}

extension TickReport {
    public func json(now: Date) -> JSONValue {
        .object([
            ("time", .date(now)),
            ("passed", .bool(passed)),
            ("jobs", .array(jobs.map { job in
                .object([
                    ("id", .string(job.id.rawValue)), ("decision", job.decision?.json ?? .null), ("pid", .optional(job.pid)),
                    ("problem", .optional(job.problem)),
                ])
            })),
            ("problems", .array(problems.map { .string($0) })),
        ])
    }
}

extension SchedulerFault {
    public var json: JSONValue {
        switch self {
        case .entryUnreadable(let path, let problem):
            .object([("kind", .string("entryUnreadable")), ("path", .string(path)), ("problem", .string(problem))])
        case .programMissing(let path):
            .object([("kind", .string("programMissing")), ("path", .string(path))])
        case .heartbeatStale(let last):
            .object([("kind", .string("heartbeatStale")), ("last", .date(last))])
        case .heartbeatUnwritable(let folder, let problem):
            .object([("kind", .string("heartbeatUnwritable")), ("folder", .string(folder)), ("problem", .string(problem))])
        case .jobsUnreadable(let folder, let problem):
            .object([("kind", .string("jobsUnreadable")), ("folder", .string(folder)), ("problem", .string(problem))])
        case .notLoaded:
            .object([("kind", .string("notLoaded"))])
        }
    }
}

extension LaunchdState {
    public var json: JSONValue {
        switch self {
        case .loaded(let end): .object([("kind", .string("loaded")), ("lastExitCode", .optional(end?.exitCode)), ("lastSignal", .optional(end?.signal))])
        case .notLoaded: .object([("kind", .string("notLoaded"))])
        case .unknown(let problem): .object([("kind", .string("unknown")), ("problem", .string(problem))])
        }
    }
}

extension TickEnd {
    fileprivate var exitCode: Int32? { if case .exited(let code) = self { code } else { nil } }
    fileprivate var signal: Int32? { if case .signal(let signal, _) = self { signal } else { nil } }
}

extension SchedulerCheck {
    public var json: JSONValue {
        let (name, faults): (String, [SchedulerFault]) = switch health {
        case .off: ("off", [])
        case .ok: ("ok", [])
        case .broken(let faults): ("broken", faults)
        }
        return .object([
            ("passed", .bool(passed)),
            ("label", .string(label)),
            ("file", .string(file)),
            ("health", .string(name)),
            ("faults", .array(faults.map(\.json))),
            ("launchd", launchd.json),
            ("program", .optional(program)),
            ("heartbeat", .date(heartbeat)),
        ])
    }
}

extension DoctorReport {
    public var json: JSONValue {
        .object([
            ("passed", .bool(passed)),
            ("scheduler", scheduler.json),
            ("environment", environment.json),
            ("agents", .array(agents.map(\.json))),
            ("jobs", .array(jobs.map(\.json))),
        ])
    }
}

extension EnvironmentCheck {
    public var json: JSONValue {
        let (kind, modes, problem): (String, [String], String?) = switch self {
        case .read(let modes): ("read", modes, nil)
        case .failed(let problem): ("failed", [], problem)
        case .notChecked: ("notChecked", [], nil)
        }
        return .object([
            ("passed", .bool(passed)), ("kind", .string(kind)), ("modes", .array(modes.map { .string($0) })),
            ("problem", .optional(problem)),
        ])
    }
}

extension AgentCheck {
    public var json: JSONValue {
        let finding: JSONValue = switch self.finding {
        case .wouldStart(let command): .object([("kind", .string("wouldStart")), ("command", command.json)])
        case .wouldEnd(let outcome): .object([("kind", .string("wouldEnd")), ("outcome", outcome.json)])
        case .dryRunFailed(let problem): .object([("kind", .string("dryRunFailed")), ("problem", .string(problem))])
        }
        return .object([
            ("passed", .bool(passed)), ("agent", .string(agent.rawValue)), ("jobs", .array(jobs.map { .string($0.rawValue) })),
            ("finding", finding),
        ])
    }
}

extension JobAttention {
    public var json: JSONValue {
        switch self {
        case .needsAttention(let id, let runID, let block, let endedAt):
            .object([
                ("kind", .string("needsAttention")), ("id", .string(id.rawValue)), ("runId", .string(runID.rawValue)),
                ("endedAt", .date(endedAt)),
            ] + block.jsonFields)
        case .unreadable(let id, let problem):
            .object([("kind", .string("unreadable")), ("id", .optional(id?.rawValue)), ("problem", .string(problem))])
        case .cannotCreateRuns(let id, let folder, let problem):
            .object([("kind", .string("cannotCreateRuns")), ("id", .string(id.rawValue)), ("folder", .string(folder)), ("problem", .string(problem))])
        }
    }
}
