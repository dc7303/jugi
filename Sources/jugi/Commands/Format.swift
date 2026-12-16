import Foundation
import JugiCore

func duration(from start: Date, to end: Date) -> String {
    let seconds = max(0, Int(end.timeIntervalSince(start)))
    return seconds < 3600 ? "\(seconds / 60)m \(seconds % 60)s" : "\(seconds / 3600)h \(seconds % 3600 / 60)m"
}

func statusName(_ status: JobStatus, of job: Job) -> String {
    switch status {
    case .running: "running"
    case .paused: "paused"
    case .needsAttention: job.enabled ? "needs attention" : "needs attention, paused"
    case .idle: "idle"
    }
}

func blockText(_ block: Block) -> String {
    plainText("blocked on \(block.on) (\(block.reason.rawValue))")
}

func shortText(_ outcome: Outcome) -> String {
    switch outcome {
    case .succeeded: "succeeded"
    case .blocked(let block): blockText(block)
    case Runner.interrupted: "stopped"
    case .failed(let exitCode?, _): "failed with exit code \(exitCode)"
    case .failed(nil, _): "failed"
    case .timedOut: "timed out"
    case .skipped: "skipped"
    }
}

/// A block's detail and its fix, then `next`, such as "run jugi run nightly". A block without a fix says "Fix that".
func detailAndFix(_ block: Block, then next: String) -> String {
    "\(sentence(block.detail)) " + (block.fix.map { "\(sentence($0)) Then \(next)." } ?? "Fix that, then \(next).")
}

/// `fullText` as a sentence, followed by the fix of a block that has one.
func fullTextAndFix(_ outcome: Outcome) -> String {
    guard case .blocked(let block) = outcome.plain, let fix = block.fix else { return sentence(fullText(outcome)) }
    return "\(sentence(fullText(outcome))) \(sentence(fix))"
}

/// Plain text even for an outcome that no run recorded, such as the one a dry run would end with.
func fullText(_ outcome: Outcome) -> String {
    switch outcome.plain {
    case .succeeded(let summary): "succeeded: \(summary)"
    case .blocked(let block): "\(blockText(block)): \(block.detail)"
    case Runner.interrupted: "stopped"
    case .failed(_, let message): "\(shortText(outcome)): \(message)"
    case .timedOut: "timed out"
    case .skipped(.overlap): "skipped: the previous run was still going"
    case .skipped(.stale): "skipped: a newer run had already run"
    }
}

/// The rows with their columns lined up in terminal columns, so that a cell with wide characters lines up too.
func table(_ rows: [[String]]) -> String {
    let widths = rows.reduce(into: [Int]()) { widths, row in
        for (column, cell) in row.enumerated() {
            if column == widths.count { widths.append(0) }
            widths[column] = max(widths[column], displayWidth(cell))
        }
    }
    return rows.map { row in
        row.enumerated().map { column, cell in
            column == row.count - 1 ? cell : cell + String(repeating: " ", count: widths[column] - displayWidth(cell))
        }.joined(separator: "  ")
    }.joined(separator: "\n")
}

func printError(_ message: String) {
    writeToStandardError("Error: \(message)\n")
}

/// Writes `text` to standard error, and drops it when the write fails, as on a full disk. `write(_:)` of FileHandle
/// would raise an exception there, which ends the process.
func writeToStandardError(_ text: String) {
    try? FileHandle.standardError.write(contentsOf: Data(text.utf8))
}
