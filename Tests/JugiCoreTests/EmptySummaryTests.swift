import Foundation
@testable import JugiCore
import Testing

private let jobID = try! JobID("inbox-digest")

private func json(_ object: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys), as: UTF8.self)
}

private func read(_ agent: Agent, _ events: [String]) -> Outcome {
    let settings = JobSettings(name: "Inbox digest", schedule: .hourly, cwd: "/work/digest")
    let data = Data(events.map { $0 + "\n" }.joined().utf8)
    return agent.adapter!.read(status: .code(0), events: data, stderr: Data(), job: jobID, settings: settings).outcome
}

private func codexMessage(_ text: String) -> String {
    json(["type": "item.completed", "item": ["type": "agent_message", "text": text]])
}

private func claudeResult(_ text: String, report: Any = NSNull()) -> String {
    json(["type": "result", "is_error": false, "result": text, "structured_output": report])
}

struct EmptySummaryTests {
    /// An agent that ends with exit code 0 and an empty last message succeeded, and its summary says so in a sentence.
    @Test(arguments: ["", "  \n", "\u{1B}[0m"])
    func anEmptyLastMessageIsASentence(message: String) {
        #expect(read(.codex, [codexMessage(message)]) == .succeeded(summary: "codex ended without a final message."))
        #expect(read(.claude, [claudeResult(message)]) == .succeeded(summary: "claude ended without a final message."))
    }

    @Test func aCompletedReportWithAnEmptySummaryIsASentenceToo() {
        let report = ["outcome": "completed", "blocked_reason": "none", "blocked_on": "", "summary": " "]
        let expected = Outcome.succeeded(summary: "The agent said that it was done but did not say what it did.")
        #expect(read(.claude, [claudeResult("", report: report)]) == expected)
        #expect(read(.codex, [codexMessage(json(report))]) == expected)
    }

    @Test func aLastMessageWithTextStaysAsItIs() {
        #expect(read(.codex, [codexMessage("All done.")]) == .succeeded(summary: "All done."))
        #expect(read(.claude, [claudeResult("All done.")]) == .succeeded(summary: "All done."))
    }
}
