import Foundation
import JugiCore

/// A run folder and what reading its `run.json` gave: a run, nil for a claim that never started, or an error.
typealias RunRecord = (id: RunID, record: Result<Run?, any Error>)

/// The newest `limit` runs of a job, newest first. A record that cannot be read stays in the list as an error.
func newestRuns(_ store: Store, of id: JobID, limit: Int) throws -> [RunRecord] {
    try store.runIDs(of: id).suffix(limit).reversed().map { runID in
        (runID, Result { try store.loadRun(runID, of: id) })
    }
}

/// The records that can be read, each with its run id. A claim that never started has a null record.
func runsJSON(_ runs: [RunRecord]) -> JSONValue {
    .array(runs.compactMap { run in
        guard case .success(let record) = run.record else { return nil }
        return .object([("id", .string(run.id.rawValue)), ("record", record?.json ?? .null)])
    })
}

/// A row for each run, with its outcome cut to one line, and the line to print after the table when one was cut.
func runRows(_ runs: [RunRecord], of id: JobID, status: JobStatus?, _ context: Context) -> (rows: [[String]], note: String?) {
    var cut = false
    let rows = runs.map { run in
        var row = runRow(run, status: status, context)
        let outcome = cell(row[4], width: CellWidth.outcome)
        cut = cut || outcome.cut
        row[4] = outcome.text
        return row
    }
    return (rows, cut ? "An outcome that ends in … is cut short. Run jugi logs \(id) <run> to read it in full." : nil)
}

/// Run id, trigger, start time, duration, and outcome.
private func runRow(_ run: RunRecord, status: JobStatus?, _ context: Context) -> [String] {
    let written: Run
    switch run.record {
    case .failure: return [run.id.rawValue, "-", "-", "-", "cannot be read"]
    case .success(nil): return [run.id.rawValue, "-", "-", "-", "claimed, never started"]
    case .success(let record?): written = record
    }
    let trigger = if case .scheduled = written.trigger { "scheduled" } else { "manual" }
    let result = if let outcome = written.outcome {
        fullText(outcome)
    } else if case .running(let current)? = status, current.id == written.id {
        "running"
    } else if status == nil {
        "no outcome recorded"
    } else {
        "stopped without recording an outcome"
    }
    let took = written.endedAt.map { duration(from: written.startedAt, to: $0) } ?? "-"
    return [run.id.rawValue, trigger, localTime(written.startedAt, context.calendar), took, result]
}

/// The run that `jugi logs` and `jugi open` show: the one named, or else the newest run that was not skipped.
func chosenRun(_ store: Store, of id: JobID, named name: String?) throws -> (id: RunID, run: Run?) {
    let runIDs = try store.runIDs(of: id)
    if let name {
        guard let runID = RunID(name), runIDs.contains(runID) else {
            throw CommandError("\(id) has no run \(name). See its runs with jugi runs \(id).")
        }
        return (runID, try store.loadRun(runID, of: id))
    }
    for runID in runIDs.reversed() {
        guard let run = try store.loadRun(runID, of: id) else { continue }
        if case .skipped? = run.outcome { continue }
        return (runID, run)
    }
    throw CommandError("\(id) has not run yet. Start a run with jugi run \(id).")
}
