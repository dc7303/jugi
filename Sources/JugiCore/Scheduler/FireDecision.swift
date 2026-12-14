import Foundation

/// What a tick does with one job: start the run for the job's latest fire time, or nothing, and why.
public enum FireDecision: Equatable, Sendable {
    case due(Date)
    case paused
    case noFireTime
    case claimed(Date)
    case beforeArmedAt(Date)
    case tooLate(Date)
    case needsAttention(Date)
    case superseded(Date, by: RunID)
}

extension Store {
    /// Only the latest fire time at or before `now` is ever considered. The reasons not to start it are checked in the
    /// order their cases are declared, and the first that applies is the answer. Only the last two read run records.
    public func fireDecision(for job: Job, now: Date, calendar: Calendar) throws -> FireDecision {
        guard job.enabled else { return .paused }
        guard let fire = job.settings.schedule.latestFire(atOrBefore: now, in: calendar) else { return .noFireTime }
        guard !Files.exists(runFolder(.scheduled(for: fire), of: job.id)) else { return .claimed(fire) }
        guard fire > job.armedAt else { return .beforeArmedAt(fire) }
        guard now.timeIntervalSince(fire) <= Double(job.settings.catchUpMinutes) * 60 else { return .tooLate(fire) }
        switch try status(of: job, now: now, calendar: calendar) {
        case .paused: return .paused
        case .needsAttention: return .needsAttention(fire)
        case .running(let run) where fire <= run.startedAt: return .superseded(fire, by: run.id)
        case .idle(let last?, _) where fire <= last.endedAt: return .superseded(fire, by: last.runID)
        case .running, .idle: return .due(fire)
        }
    }
}
