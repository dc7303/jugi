import Foundation

/// The report every agent ends a run with. The instruction and the schema are the same for every adapter.
public enum Report: Equatable, Sendable {
    case completed(summary: String)
    case blocked(reason: BlockReason, on: String, summary: String)

    public static let instruction = """
        You are running unattended on a schedule, started by jugi. Nobody can answer a question or approve anything during this run.

        If something the task needs fails because of access, stop and report it. Do not work around it, and do not try another account or another tool. An access failure is any of these: credentials that are missing, invalid, or expired. A tool, CLI, API, or MCP server that asks you to log in or is not connected. A tool call that is denied because it needs approval.

        End the run with this report:
        - outcome: "completed" when the task is done, or "blocked" when something stopped it.
        - blocked_reason: "authentication" for a login or credential problem, "permission" for a denied tool call or a missing access right, "other" for any other blocker, "none" when completed.
        - blocked_on: the short name of the platform or tool that blocked you, such as "GitHub CLI" or "Linear MCP". An empty string when completed.
        - summary: one or two sentences. Say what you did, or what failed and what the user should do.
        """

    public static let schema: JSONValue = {
        func text(_ values: [String]? = nil) -> JSONValue {
            .object([("type", .string("string"))] + (values.map { [("enum", .array($0.map(JSONValue.string)))] } ?? []))
        }
        let fields: [(key: String, value: JSONValue)] = [
            ("outcome", text(["completed", "blocked"])),
            ("blocked_reason", text(["none", "authentication", "permission", "other"])),
            ("blocked_on", text()),
            ("summary", text()),
        ]
        return .object([
            ("type", .string("object")),
            ("properties", .object(fields)),
            ("required", .array(fields.map { .string($0.key) })),
            ("additionalProperties", .bool(false)),
        ])
    }()

    /// nil unless `object` is a report with a known outcome. A blocked report counts whatever else it lacks, so a
    /// block that an agent reported is never lost.
    public init?(parsing object: Any?) {
        guard let fields = object as? [String: Any] else { return nil }
        switch fields["outcome"] as? String {
        case "completed":
            guard let summary = (fields["summary"] as? String).map(plainText) else { return nil }
            self = .completed(summary: summary.allSatisfy(\.isWhitespace) ? "The agent said that it was done but did not say what it did." : summary)
        case "blocked":
            let reason: BlockReason = switch fields["blocked_reason"] as? String {
            case "authentication": .authentication
            case "permission": .permission
            default: .other
            }
            // Cleaned first, so that a summary or a name of nothing but escape sequences counts as missing.
            let summary = (fields["summary"] as? String).map(plainText).flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
            self = .blocked(
                reason: reason, on: platformName(plainText(fields["blocked_on"] as? String ?? "")),
                summary: summary ?? "The agent said that it was blocked but did not say why."
            )
        default:
            return nil
        }
    }
}
