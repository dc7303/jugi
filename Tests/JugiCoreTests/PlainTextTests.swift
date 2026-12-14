import Foundation
@testable import JugiCore
import Testing

struct PlainTextTests {
    @Test(arguments: [
        ("colours", "\u{1B}[1;31mred\u{1B}[0m and \u{1B}[38;5;208morange\u{1B}[m", "red and orange"),
        ("a cursor move and a line erase", "done\u{1B}[2K\u{1B}[1Ablocked", "doneblocked"),
        ("a link that ends with ST", "\u{1B}]8;;https://example.com\u{1B}\\the page\u{1B}]8;;\u{1B}\\", "the page"),
        ("a title that ends with BEL", "\u{1B}]0;owned\u{07}text", "text"),
        ("a device control string", "a\u{1B}Pq#0;2;0;0;0\u{1B}\\b", "ab"),
        ("two-byte sequences", "\u{1B}7saved\u{1B}8 \u{1B}(Bset", "saved set"),
        ("a sequence that is cut off", "\u{1B}[31", "\u{FFFD}[31"),
        ("a string that is cut off by a line break", "\u{1B}]0;title\nnext", "\u{FFFD}]0;title\nnext"),
        ("an escape at the end", "end\u{1B}", "end\u{FFFD}"),
        ("a carriage return before a newline", "one\r\ntwo\r\n", "one\ntwo\n"),
        ("a carriage return alone", "succeeded\rblocked", "succeeded\u{FFFD}blocked"),
        ("a carriage return at the end", "end\r", "end\u{FFFD}"),
        ("other control characters", "a\u{07}b\u{08}c\u{00}d\u{7F}e\u{85}f\u{9B}31m", "a\u{FFFD}b\u{FFFD}c\u{FFFD}d\u{FFFD}e\u{FFFD}f\u{FFFD}31m"),
        ("characters that change the direction of text",
         "\u{202E}txt.exe\u{202C} \u{2066}a\u{2069} \u{200F}\u{061C}", "\u{FFFD}txt.exe\u{FFFD} \u{FFFD}a\u{FFFD} \u{FFFD}\u{FFFD}"),
        ("newlines, tabs, and other text stay", "line\tcell\n한국어 👩‍💻 café", "line\tcell\n한국어 👩‍💻 café"),
    ])
    func controlCharactersAreRemovedOrReplaced(_ rule: String, text: String, plain: String) {
        #expect(plainText(text) == plain, "\(rule)")
        #expect(plainText(plainText(text)) == plain, "\(rule), twice")
    }

    @Test func anEndingHoldsNoControlCharacterWhoeverBuiltIt() {
        let colour = "\u{1B}[31mGitHub CLI\u{1B}[0m"
        let block = Block(reason: .other, on: colour, detail: "gh said\r\u{202E}no", fix: "Run \u{1B}[1mgh auth login\u{1B}[0m.")
        var ending = Run.Ending(at: Date(timeIntervalSince1970: 0), outcome: .blocked(block))
        #expect(ending.outcome == .blocked(Block(reason: .other, on: "GitHub CLI", detail: "gh said\u{FFFD}\u{FFFD}no", fix: "Run gh auth login.")))
        ending.outcome = .failed(exitCode: 1, message: "\u{1B}[2Jcleared")
        #expect(ending.outcome == .failed(exitCode: 1, message: "cleared"))
        #expect(Run.Ending(at: Date(timeIntervalSince1970: 0), outcome: .succeeded(summary: "ok\u{07}")).outcome == .succeeded(summary: "ok\u{FFFD}"))
    }

    /// A run.json from before this rule, or edited by hand, is cleaned when it is read.
    @Test func aRunFileWithControlCharactersIsCleanedWhenItIsRead() throws {
        let text = #"""
            {"schemaVersion": 1, "id": "20261208T100000Z-s", "jobId": "inbox-digest", "trigger": "manual", "scheduledFor": null,
             "startedAt": "2026-12-08T10:00:00Z", "endedAt": "2026-12-08T10:01:00Z", "pid": 7,
             "outcome": {"kind": "blocked", "reason": "other", "on": "\u001b[31mtracker\u001b[0m", "detail": "done\r‮blocked"},
             "agent": "claude", "model": null, "effort": null, "sessionId": null, "costUSD": null}
            """#
        let run = try JSONDecoder().decode(Run.self, from: Data(text.utf8))
        #expect(run.outcome == .blocked(Block(reason: .other, on: "tracker", detail: "done\u{FFFD}\u{FFFD}blocked")))
    }

    @Test func aReportOfNothingButEscapeSequencesCountsAsMissing() {
        let report = Report(parsing: ["outcome": "blocked", "blocked_reason": "other", "blocked_on": "\u{1B}[0m", "summary": " \u{1B}[2K "])
        #expect(report == .blocked(reason: .other, on: Block.unknownPlatform, summary: "The agent said that it was blocked but did not say why."))
        #expect(Report(parsing: ["outcome": "completed", "summary": "\u{1B}[32mPosted.\u{1B}[0m"]) == .completed(summary: "Posted."))
    }

    @Test func outputOfNothingButEscapeSequencesHasNoLastLines() {
        #expect(lastLines(of: Data("\u{1B}[31m\n\u{1B}[0m\r\n".utf8)) == "")
        #expect(lastLines(of: Data("\u{1B}[31mFAIL\u{1B}[0m: 2 tests\r\n".utf8)) == "FAIL: 2 tests")
    }
}
