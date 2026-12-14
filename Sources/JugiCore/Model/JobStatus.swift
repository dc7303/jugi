import Foundation

/// Computed from the files on every read and never stored.
public enum JobStatus: Equatable, Sendable {
    case running(Run)
    case paused(last: LastRun?)
    case needsAttention(runID: RunID, block: Block, endedAt: Date)
    case idle(last: LastRun?, nextFire: Date?)
}

/// The run that a person reads as a job's last run: its newest counted run, or when no run counts, its newest run that
/// is not skipped.
public struct LastRun: Equatable, Sendable {
    public let runID: RunID
    public let outcome: Outcome
    public let endedAt: Date

    public init(runID: RunID, outcome: Outcome, endedAt: Date) {
        self.runID = runID
        self.outcome = outcome
        self.endedAt = endedAt
    }
}

extension JobStatus {
    /// `runs` is newest first. It is read lazily and only as far as the rules need.
    public init(job: Job, runs: some Sequence<Run>, lockHeld: Bool, now: Date, calendar: Calendar) {
        // A skipped record is written while another run still holds the lock, so it never decides anything.
        var remaining = runs.lazy.filter { if case .skipped? = $0.outcome { false } else { true } }.makeIterator()
        let newest = remaining.next()
        if let newest, newest.ending == nil, lockHeld {
            self = .running(newest)
            return
        }

        var counted: LastRun?
        var candidate = newest
        while let run = candidate {
            let ended = LastRun(run)
            if ended.endedAt > job.armedAt {
                counted = ended
                break
            }
            // Runs of one job never overlap, so every older run ended before this one started.
            if run.startedAt <= job.armedAt { break }
            candidate = remaining.next()
        }

        if let counted, case .blocked(let block) = counted.outcome {
            self = .needsAttention(runID: counted.runID, block: block, endedAt: counted.endedAt)
            return
        }
        let last = counted ?? newest.map(LastRun.init)
        self = job.enabled ? .idle(last: last, nextFire: job.settings.schedule.nextFire(after: now, in: calendar)) : .paused(last: last)
    }
}

extension LastRun {
    /// A run with no outcome whose lock is free was interrupted, and ended when it started.
    fileprivate init(_ run: Run) {
        let ending = run.ending ?? Run.Ending(at: run.startedAt, outcome: .interrupted)
        self.init(runID: run.id, outcome: ending.outcome, endedAt: ending.at)
    }
}
