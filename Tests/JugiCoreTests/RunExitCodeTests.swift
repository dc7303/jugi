import JugiCore
import Testing

@Test(arguments: [
    (Outcome.succeeded(summary: "Posted the summary."), Int32(0)),
    (.failed(exitCode: 1, message: "the agent failed"), 1),
    (.failed(exitCode: nil, message: "the agent was stopped"), 1),
    (Outcome.interrupted, 1),
    (.timedOut, 1),
    (.blocked(Block(reason: .authentication, on: "GitHub CLI", detail: "gh asked for gh auth login")), 2),
    (.blocked(Block(reason: .precheck, on: "gh auth status", detail: "exit 1")), 2),
    (.skipped(.overlap), 3),
    (.skipped(.stale), 3),
] as [(Outcome, Int32)])
func jugiRunExitsWithTheCodeOfItsOutcome(outcome: Outcome, code: Int32) {
    #expect(RunExitCode(outcome).rawValue == code)
}

@Test func nothingRanIsExitCode3() {
    #expect(RunExitCode.nothingRan.rawValue == 3)
}
