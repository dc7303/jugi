import Foundation

/// A tool call of the agent in a Claude Code stream.
struct StreamCall {
    let id: String
    let tool: String
    let input: [String: Any]

    static func bash(_ id: String, _ command: String) -> StreamCall {
        StreamCall(id: id, tool: "Bash", input: ["command": command, "description": "Run it"])
    }
}

/// What became of a tool call.
enum CallEnding {
    /// Claude Code's permission rules denied it.
    case denied
    /// It ran and failed with this error.
    case failed(String)
    case succeeded
}

/// Where a stream records that Claude Code's rules denied a call.
enum DenialRecord {
    /// A `permission_denied` event.
    case event
    /// The result's `permission_denials`.
    case result
}

/// A stream-json run as Claude Code writes it: the init event with the MCP servers and their status, then each turn as
/// an assistant message that makes its calls, one event per call, followed by what became of each call, then the
/// report as a StructuredOutput call, and the result, whose `permission_denials` lists every denied call.
/// `unseenDenials` adds denials of calls that the stream does not show. `denialsIn` says where the stream records a
/// denial, and `messageIDs` whether an assistant event has its message's id.
func claudeStream(
    servers: [(name: String, status: String)] = [],
    turns: [[(StreamCall, CallEnding)]],
    text: String? = nil,
    report: [String: Any],
    unseenDenials: [StreamCall] = [],
    denialsIn records: Set<DenialRecord> = [.event, .result],
    messageIDs: Bool = true
) -> Data {
    func event(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys), as: UTF8.self)
    }
    func assistant(_ message: String, _ block: [String: Any]) -> String {
        var content: [String: Any] = ["role": "assistant", "content": [block]]
        if messageIDs { content["id"] = message }
        return event(["type": "assistant", "message": content, "parent_tool_use_id": NSNull()])
    }
    func toolResult(_ call: String, _ content: String, isError: Bool) -> String {
        var block: [String: Any] = ["type": "tool_result", "tool_use_id": call, "content": content]
        if isError { block["is_error"] = true }
        return event(["type": "user", "message": ["role": "user", "content": [block]], "parent_tool_use_id": NSNull()])
    }
    func denial(_ call: StreamCall) -> [String: Any] {
        ["tool_name": call.tool, "tool_use_id": call.id, "tool_input": call.input]
    }
    var lines = [event([
        "type": "system", "subtype": "init", "session_id": "session-1",
        "mcp_servers": servers.map { ["name": $0.name, "status": $0.status] },
    ])]
    var denials: [[String: Any]] = []
    for (number, turn) in turns.enumerated() {
        for (call, _) in turn {
            lines.append(assistant("msg_\(number)", ["type": "tool_use", "id": call.id, "name": call.tool, "input": call.input]))
        }
        for (call, ending) in turn {
            switch ending {
            case .denied:
                let message = "\(call.tool) needs approval, and nobody can give it in this run."
                if records.contains(.event) {
                    lines.append(event(["type": "system", "subtype": "permission_denied", "tool_name": call.tool, "tool_use_id": call.id, "message": message]))
                }
                lines.append(toolResult(call.id, message, isError: true))
                if records.contains(.result) { denials.append(denial(call)) }
            case .failed(let error):
                lines.append(toolResult(call.id, error, isError: true))
            case .succeeded:
                lines.append(toolResult(call.id, "Done.", isError: false))
            }
        }
    }
    if let text {
        lines.append(assistant("msg_text", ["type": "text", "text": text]))
    }
    lines.append(assistant("msg_report", ["type": "tool_use", "id": "toolu_report", "name": "StructuredOutput", "input": report]))
    lines.append(toolResult("toolu_report", "Structured output provided successfully", isError: false))
    lines.append(event([
        "type": "result", "subtype": "success", "is_error": false, "terminal_reason": "completed", "result": "",
        "session_id": "session-1", "total_cost_usd": 0.01, "structured_output": report,
        "permission_denials": denials + unseenDenials.map(denial),
    ]))
    return Data((lines.joined(separator: "\n") + "\n").utf8)
}

/// A blocked report as the agent writes it.
func blockedReport(_ reason: String, on: String, summary: String) -> [String: Any] {
    ["outcome": "blocked", "blocked_reason": reason, "blocked_on": on, "summary": summary]
}
