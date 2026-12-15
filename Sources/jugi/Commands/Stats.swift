import ArgumentParser
import Foundation
import JugiCore
import os

struct Stats: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show how long each job's runs take, the tokens and cost they report, and the disk their records take."
    )

    @Argument(help: "Id of a job to show in detail. Without it, every job gets one line.")
    var id: String?

    @Option(help: "Count only the runs of the last this many days. Without it, every run that a job keeps counts.")
    var days: Int?

    @Flag(help: "Print JSON.")
    var json = false

    func validate() throws {
        if let days, days < 1 { throw ValidationError("--days must be at least 1.") }
    }

    func run() throws {
        let context = Context.current()
        let since = days.map { max(context.now.addingTimeInterval(-Double($0) * 86_400), Date(timeIntervalSince1970: 0)) }
        var problems: [String] = []
        if let id {
            let entry = try JobStatistics(context.store.loadJob(JobID(id)), since: since, context, problems: &problems)
            if json {
                print(entry.json(since: since).serialized(expandedLevels: 1))
            } else {
                printDetail(entry)
            }
        } else {
            var entries: [JobStatistics] = []
            for id in try context.store.jobIDs() {
                do {
                    entries.append(try JobStatistics(context.store.loadJob(id), since: since, context, problems: &problems))
                } catch {
                    problems.append("\(error)")
                }
            }
            if json {
                print(JSONValue.array(entries.map { $0.json(since: since) }).serialized(expandedLevels: 2))
            } else if entries.isEmpty && problems.isEmpty {
                print("No jobs yet. Add one with jugi add <id> --daily 09:00 --prompt <text>.")
            } else if !entries.isEmpty {
                printOverview(entries)
            }
        }
        for problem in problems { printError(problem) }
        if !problems.isEmpty { throw ExitCode.failure }
    }

    private func printOverview(_ entries: [JobStatistics]) {
        var cut = false
        let rows = entries.map { entry -> [String] in
            let statistics = entry.statistics
            let outcomes = cell(outcomesText(statistics.outcomes), width: CellWidth.outcomes)
            cut = cut || outcomes.cut
            let seconds: [String] = statistics.seconds.map { [secondsText($0.typical), secondsText($0.most)] } ?? ["-", "-"]
            let tokens: [String] = [statistics.tokens.map { tokenText($0.typical) } ?? "none", statistics.tokenTotal.map { tokenText($0.total) } ?? "none"]
            let cost: [String] = [statistics.cost.map { costText($0.typical) } ?? "none", statistics.costTotal.map(costText) ?? "none"]
            return [entry.job.id.rawValue, "\(statistics.runs)", outcomes.text] + seconds + tokens + cost + [sizeText(statistics.diskTotal)]
        }
        print(table([["ID", "RUNS", "OUTCOMES", "TYPICAL", "LONGEST", "TOKENS/RUN", "TOKENS", "COST/RUN", "COST", "DISK"]] + rows))
        if entries.count > 1 {
            let runs = entries.reduce(0) { $0 + $1.statistics.runs }
            let tokens = entries.compactMap(\.statistics.tokenTotal)
            let cost = entries.compactMap(\.statistics.costTotal)
            let disk = entries.reduce(0) { $0 + $1.statistics.diskTotal }
            let tokenWords = tokens.first.map { tokenText(tokens.dropFirst().reduce($0, +).total) + " tokens" } ?? "no tokens reported"
            print("In all: \(counted(runs, "run")), \(tokenWords), \(cost.isEmpty ? "no cost reported" : costText(cost.reduce(0, +))), \(sizeText(disk)) on disk.")
        }
        print(windowSentence(of: entries.map(\.job)))
        print("TYPICAL, TOKENS/RUN, and COST/RUN are the median run's. Times count the runs whose agent or command started and that")
        print("ended, and TOKENS and COST count the runs whose agent reported them. Codex reports no cost, and a command reports neither.")
        if cut { print("A cell that ends in … is cut short. Run jugi stats <id> to read it in full.") }
    }

    private func printDetail(_ entry: JobStatistics) {
        let job = entry.job
        let statistics = entry.statistics
        print("\(job.id): \(job.settings.name)")
        print(windowSentence(of: [job]))
        print()
        let runsCommand = job.settings.agent == .command
        let started = runsCommand ? "command" : "agent"
        var rows = [["Runs", statistics.runs == 0 ? "none" : "\(statistics.runs): \(outcomesText(statistics.outcomes))"]]
        if let seconds = statistics.seconds {
            rows.append(["Time", "typical \(secondsText(seconds.typical)), longest \(secondsText(seconds.most)) in run \(seconds.mostRun), over the \(counted(seconds.runs, "run")) whose \(started) started and that ended"])
        } else {
            rows.append(["Time", "none: no run whose \(started) started has ended"])
        }
        rows.append(["Timeout", "\(job.settings.timeoutMinutes) minutes"])
        let unreported = statistics.unreportedTokens
        if let tokens = statistics.tokens, let total = statistics.tokenTotal {
            let others = unreported == 0 ? "" : "; \(counted(unreported, "other run")) whose agent started reported none"
            rows.append(["Tokens", "\(tokenText(total.total)) in all, over \(counted(tokens.runs, "run"))\(others)"])
            rows.append(["Tokens per run", "typical \(tokenText(tokens.typical)), most \(tokenText(tokens.most)) in run \(tokens.mostRun)"])
            let reasoning = total.reasoning.map { " with \(tokenText($0)) reasoning" } ?? ""
            rows.append(["Token kinds", "input \(tokenText(total.input)), cache read \(tokenText(total.cacheRead)), cache write \(tokenText(total.cacheWrite)), output \(tokenText(total.output))\(reasoning)"])
        } else if runsCommand {
            rows.append(["Tokens", "none: a command reports no tokens"])
        } else {
            rows.append(["Tokens", unreported == 0 ? "none: no run reported them" : "none: \(counted(unreported, "run")) whose agent started reported none"])
        }
        if let cost = statistics.cost, let total = statistics.costTotal {
            rows.append(["Cost", "\(costText(total)) in all, over \(counted(cost.runs, "run"))"])
            rows.append(["Cost per run", "typical \(costText(cost.typical)), most \(costText(cost.most)) in run \(cost.mostRun)"])
        } else {
            let none = switch job.settings.agent {
            case .claude: "none: no run reported one"
            case .codex: "none: Codex reports no cost"
            case .command: "none: a command reports no cost"
            }
            rows.append(["Cost", none])
        }
        if let disk = statistics.disk {
            rows.append(["Disk", "\(sizeText(statistics.diskTotal)) in \(counted(disk.runs, "run folder"))"])
            rows.append(["Disk per run", "typical \(sizeText(disk.typical)), largest \(sizeText(disk.most)) in run \(disk.mostRun)"])
        } else {
            rows.append(["Disk", "none: no run folders"])
        }
        print(table(rows))
    }

    private func windowSentence(of jobs: [Job]) -> String {
        guard let days else {
            return jobs.count == 1
                ? "Counts every run that jugi keeps of the job. Once a day, jugi deletes the runs older than its History of \(counted(jobs[0].settings.historyDays, "day"))."
                : "Counts every run that jugi keeps. Once a day, jugi deletes the runs older than each job's History."
        }
        let shorter = jobs.filter { $0.settings.historyDays < days }.map { " \($0.id) keeps only \(counted($0.settings.historyDays, "day")) of runs." }
        return "Counts the runs of the last \(counted(days, "day"))." + shorter.joined()
    }
}

extension CellWidth {
    static let outcomes = 30
}

private struct JobStatistics {
    let job: Job
    let statistics: RunStatistics

    init(_ job: Job, since: Date?, _ context: Context, problems: inout [String]) throws {
        let store = context.store
        var reads: [FolderRead]?
        let status = try store.readRuns(of: job.id) { lockHeld in
            // A second call comes after a run took the lock during the first, and works the status out again from the
            // folders that the first call read.
            let read = try reads ?? store.runIDs(of: job.id).filter { runID in since.map { runID.isAtOrAfter($0) } ?? true }
                .concurrentMap { FolderRead($0, of: job.id, store) }
            reads = read
            return JobStatus(
                job: job, runs: read.reversed().lazy.compactMap(\.folder.run), lockHeld: lockHeld, now: context.now,
                calendar: context.calendar
            )
        }
        problems += reads?.flatMap(\.problems) ?? []
        let folders = reads?.map(\.folder) ?? []
        let going: RunID? = if case .running(let run) = status { run.id } else { nil }
        self.job = job
        statistics = RunStatistics(folders: folders, going: going)
    }

    func json(since: Date?) -> JSONValue {
        let statistics = statistics
        let outcomes = statistics.outcomes
        let total = statistics.tokenTotal
        return .object([
            ("id", .string(job.id.rawValue)),
            ("agent", .string(job.settings.agent.rawValue)),
            ("since", since.map { .date($0) } ?? .null),
            ("runs", .int(statistics.runs)),
            ("outcomes", .object([
                ("succeeded", .int(outcomes.succeeded)), ("blocked", .int(outcomes.blocked)), ("failed", .int(outcomes.failed)),
                ("timedOut", .int(outcomes.timedOut)), ("skipped", .int(outcomes.skipped)), ("running", .int(outcomes.running)),
            ])),
            ("seconds", spreadJSON(statistics.seconds, counted: "runs") { .int($0) }),
            ("tokens", spreadJSON(statistics.tokens, counted: "runs") { .int($0) }),
            ("tokenTotal", total.map { total in
                .object([
                    ("total", .int(total.total)), ("input", .int(total.input)), ("cacheRead", .int(total.cacheRead)),
                    ("cacheWrite", .int(total.cacheWrite)), ("output", .int(total.output)), ("reasoning", total.reasoning.map { .int($0) } ?? .null),
                ])
            } ?? .null),
            ("unreportedTokens", .int(statistics.unreportedTokens)),
            ("costUSD", spreadJSON(statistics.cost, counted: "runs") { .optional($0) }),
            ("costTotalUSD", .optional(statistics.costTotal)),
            ("diskBytes", spreadJSON(statistics.disk, counted: "folders") { .int($0) }),
            ("diskTotalBytes", .int(statistics.diskTotal)),
        ])
    }
}

private struct FolderRead: Sendable {
    var folder: RunStatistics.Folder
    var problems: [String] = []

    init(_ id: RunID, of job: JobID, _ store: Store) {
        var run: Run?
        do {
            run = try store.loadRun(id, of: job)
        } catch {
            problems.append("\(error)")
        }
        let agentStarted = store.agentStarted(in: id, of: job)
        let bytes = diskUsage(store.runFolder(id, of: job).path, problems: &problems)
        folder = RunStatistics.Folder(id: id, run: run, agentStarted: agentStarted, bytes: bytes)
    }
}

extension Array where Element: Sendable {
    /// Works out the transforms side by side, and returns them in the order of the elements.
    fileprivate func concurrentMap<Result: Sendable>(_ transform: @Sendable (Element) -> Result) -> [Result] {
        let results = OSAllocatedUnfairLock(initialState: [Result?](repeating: nil, count: count))
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let result = transform(self[index])
            results.withLock { $0[index] = result }
        }
        return results.withLock { $0 }.compactMap { $0 }
    }
}

private func spreadJSON<Value>(_ spread: RunStatistics.Spread<Value>?, counted: String, _ value: (Value) -> JSONValue) -> JSONValue {
    guard let spread else { return .null }
    return .object([
        (counted, .int(spread.runs)), ("typical", value(spread.typical)), ("most", value(spread.most)), ("mostRun", .string(spread.mostRun.rawValue)),
    ])
}

/// As du does, counts what it can read and adds a problem for each entry that it cannot read, other than one that is gone.
private func diskUsage(_ path: String, problems: inout [String]) -> Int {
    var info = stat()
    guard lstat(path, &info) == 0 else {
        if errno != ENOENT { problems.append(errnoProblem(path)) }
        return 0
    }
    var bytes = Int(info.st_blocks) * Int(S_BLKSIZE)
    guard info.st_mode & S_IFMT == S_IFDIR else { return bytes }
    guard let folder = opendir(path) else {
        if errno != ENOENT { problems.append(errnoProblem(path)) }
        return bytes
    }
    defer { closedir(folder) }
    while true {
        errno = 0
        guard let entry = readdir(folder) else {
            if errno != 0 { problems.append(errnoProblem(path)) }
            return bytes
        }
        let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
        if name != "." && name != ".." { bytes += diskUsage(path + "/" + name, problems: &problems) }
    }
}

private func errnoProblem(_ path: String) -> String {
    "\(JugiError.fileSystem(path: path, problem: String(cString: strerror(errno))))"
}

private func outcomesText(_ outcomes: RunStatistics.Outcomes) -> String {
    let counts = [
        (outcomes.succeeded, "succeeded"), (outcomes.blocked, "blocked"), (outcomes.failed, "failed"), (outcomes.timedOut, "timed out"),
        (outcomes.skipped, "skipped"), (outcomes.running, "running"),
    ]
    let text = counts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    return text.isEmpty ? "-" : text
}

private func counted(_ count: Int, _ noun: String) -> String {
    count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
}

private func secondsText(_ seconds: Int) -> String {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    return duration(from: start, to: start.addingTimeInterval(Double(seconds)))
}

private func tokenText(_ count: Int) -> String {
    scaled(count, step: 1000, units: ["", "K", "M", "B", "T"])
}

private func sizeText(_ bytes: Int) -> String {
    scaled(bytes, step: 1024, units: [" B", " KiB", " MiB", " GiB", " TiB"])
}

private func scaled(_ value: Int, step: Double, units: [String]) -> String {
    var amount = Double(value)
    var unit = 0
    while unit + 1 < units.count, amount >= step - 0.5 {
        amount /= step
        unit += 1
    }
    guard unit > 0 else { return "\(value)\(units[0])" }
    let text = String(format: amount < 99.95 ? "%.1f" : "%.0f", amount)
    return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + units[unit]
}

private func costText(_ usd: Double) -> String {
    usd > 0 && usd < 0.005 ? "<$0.01" : "$" + String(format: "%.2f", usd)
}
