import Foundation

/// What `Store.stopRun` found.
public enum StopResult: Equatable, Sendable {
    /// No run of the job was going.
    case notRunning
    /// The run that was going has ended, as this record says: `Runner.interrupted` when the stop ended it, and otherwise
    /// how the run ended before the stop reached it.
    case stopped(Run)
}

/// Why `Store.stopRun` did not stop the run that is going.
public enum StopError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The run still held the job lock `waited` after its `jugi run` got SIGTERM.
    case stillRunning(JobID, waited: Duration)
    /// The process that holds the job lock is not the `jugi run` that the run's record names.
    case notItsRun(JobID, holder: Int32)
    /// SIGTERM could not be sent to the run's `jugi run`.
    case cannotSignal(JobID, pid: Int32, problem: String)

    public var description: String {
        switch self {
        case .stillRunning(let id, let waited):
            "The run of \(id) is still going \(waited.inSeconds) after jugi stop asked it to stop. Run jugi stop \(id) again to wait longer."
        case .notItsRun(let id, let holder):
            "\(id) is running, but process \(holder), which holds its job lock, is not the jugi run that the run's record names, so jugi stop did not signal it. See what it is with ps -p \(holder)."
        case .cannotSignal(let id, let pid, let problem):
            "jugi stop could not send SIGTERM to process \(pid), the jugi run of \(id): \(problem)."
        }
    }
}

extension Store {
    /// How long `stopRun` waits for the run to end after SIGTERM: the 5 seconds that `jugi run` gives its agent or
    /// command before SIGKILL, and 10 more for the run to record how it ended.
    public static let stopPatience = RunLimits().stopGrace + .seconds(10)

    /// Stops the job's run that is going, and returns once it has ended, which is when its `jugi run` lets go of the job
    /// lock. It sends SIGTERM to that `jugi run` alone, never to a process group and never SIGKILL, because `jugi run`
    /// stops its agent or command and records the run itself, as `Runner.interrupted`. It is the job lock's holder while
    /// the job's status is running, and only when it is the process that the run's record names.
    public func stopRun(of id: JobID) throws -> StopResult {
        try stopRun(of: id, settle: .seconds(3), patience: Self.stopPatience)
    }

    /// `settle` bounds the wait while the lock's holder is another process than the one that the run's record names,
    /// such as a run that took the lock and has not written its record yet, or `jugi rm`.
    func stopRun(of id: JobID, settle: Duration, patience: Duration) throws -> StopResult {
        let lock = lock(of: id)
        let settled = ContinuousClock.now + settle
        while true {
            // The time and the calendar decide only the other statuses.
            guard case .running(let run) = try status(of: loadJob(id), now: Date(), calendar: Calendar(identifier: .gregorian)),
                  let holder = try lock.holder()
            else { return .notRunning }
            if isTheJugiRun(holder, of: run) { return try stop(run, holder: holder, lock: lock, patience: patience) }
            guard ContinuousClock.now < settled else { throw StopError.notItsRun(id, holder: holder) }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    /// Whether `pid` is the `jugi run` that wrote `run`: the record names it, it started from an executable named jugi, and
    /// it started by the second in which the run started, so it is not a process that got the pid after the run's process
    /// ended.
    private func isTheJugiRun(_ pid: pid_t, of run: Run) -> Bool {
        guard run.pid == pid, let process = RunningProcess(pid) else { return false }
        return process.name == "jugi" && process.startSecond <= Int(run.startedAt.timeIntervalSince1970)
    }

    private func stop(_ run: Run, holder: pid_t, lock: JobLock, patience: Duration) throws -> StopResult {
        if kill(holder, SIGTERM) != 0 {
            let code = errno
            // The process ended since it was checked, so the lock is free or about to be.
            guard code == ESRCH else { throw StopError.cannotSignal(run.jobID, pid: holder, problem: String(cString: strerror(code))) }
        }
        let deadline = ContinuousClock.now + patience
        while try lock.holder() == holder {
            guard ContinuousClock.now < deadline else { throw StopError.stillRunning(run.jobID, waited: patience) }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return .stopped(try loadRun(run.id, of: run.jobID) ?? run)
    }
}

/// A process as the kernel describes it.
private struct RunningProcess {
    /// The name of the executable that it started from, which the kernel keeps after that file is deleted, as installing
    /// Jugi.app again does while a run is going.
    let name: String
    /// The second in which it started.
    let startSecond: Int

    /// nil when no process has the pid, or when this process may not read it.
    init?(_ pid: pid_t) {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        name = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        startSecond = Int(info.pbi_start_tvsec)
    }
}
