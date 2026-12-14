import Foundation
@testable import JugiCore
import Testing

private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(text.utf8))
}

struct BlockFixTests {
    /// A run.json from before blocks had a fix reads, and its block has none.
    @Test func aBlockWithoutTheFixKeyReads() throws {
        let old = #"{"kind": "blocked", "reason": "permission", "on": "Codex sandbox", "detail": "The sandbox denied it."}"#
        #expect(try decode(Outcome.self, old) == .blocked(Block(reason: .permission, on: "Codex sandbox", detail: "The sandbox denied it.")))
    }

    /// The menu bar app tells a named platform from none by this value, so it is one public constant.
    @Test func aBlockWhoseAgentNamedNoPlatformIsOnTheUnknownPlatform() {
        #expect(Block.unknownPlatform == "unknown")
        #expect(Report(parsing: ["outcome": "blocked", "blocked_on": " "]) == .blocked(
            reason: .other, on: Block.unknownPlatform, summary: "The agent said that it was blocked but did not say why."
        ))
    }

    @Test func theStatusOfAJobThatNeedsAttentionCarriesTheFix() {
        let runID = RunID("20261208T100000Z-s")!
        let endedAt = Date(timeIntervalSince1970: 1_765_188_000)
        let block = Block(reason: .authentication, on: "Codex", detail: "codex login status says it is not logged in.", fix: "Log in with codex login.")
        #expect(JobStatus.needsAttention(runID: runID, block: block, endedAt: endedAt).json.serialized(expandedLevels: 0)
            == #"{"kind": "needsAttention", "runId": "20261208T100000Z-s", "endedAt": "2025-12-08T10:00:00Z", "reason": "authentication", "on": "Codex", "detail": "codex login status says it is not logged in.", "fix": "Log in with codex login."}"#)
        let without = Block(reason: .other, on: "GitHub CLI", detail: "Stuck.")
        #expect(JobStatus.needsAttention(runID: runID, block: without, endedAt: endedAt).json.serialized(expandedLevels: 0).hasSuffix(#""detail": "Stuck.", "fix": null}"#))
    }
}
