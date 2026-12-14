import Foundation

/// JSON written in a fixed key order, so that files people edit by hand stay stable across saves.
public enum JSONValue: Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([(key: String, value: JSONValue)])

    public static func date(_ date: Date?) -> JSONValue {
        date.map { .string(isoDate.format($0)) } ?? .null
    }

    public static func optional(_ value: String?) -> JSONValue {
        value.map { .string($0) } ?? .null
    }

    public static func optional(_ value: Int32?) -> JSONValue {
        value.map { .int(Int($0)) } ?? .null
    }

    public static func optional(_ value: Double?) -> JSONValue {
        value.map { .double($0) } ?? .null
    }

    /// Lays out the first `expandedLevels` levels one entry per line and writes deeper levels on one line.
    public func serialized(expandedLevels: Int) -> String {
        var text = ""
        write(to: &text, indent: "", expandedLevels: expandedLevels)
        return text
    }

    private func write(to text: inout String, indent: String, expandedLevels: Int) {
        switch self {
        case .null: text += "null"
        case .bool(let value): text += value ? "true" : "false"
        case .int(let value): text += String(value)
        case .double(let value): text += value.isFinite ? value.description : "null"
        case .string(let value): Self.writeQuoted(value, to: &text)
        case .array(let items):
            writeContainer(items, open: "[", close: "]", to: &text, indent: indent, expandedLevels: expandedLevels) { item, text, indent, levels in
                item.write(to: &text, indent: indent, expandedLevels: levels)
            }
        case .object(let members):
            writeContainer(members, open: "{", close: "}", to: &text, indent: indent, expandedLevels: expandedLevels) { member, text, indent, levels in
                Self.writeQuoted(member.key, to: &text)
                text += ": "
                member.value.write(to: &text, indent: indent, expandedLevels: levels)
            }
        }
    }

    private func writeContainer<Element>(
        _ elements: [Element], open: String, close: String, to text: inout String, indent: String, expandedLevels: Int,
        writeElement: (Element, inout String, String, Int) -> Void
    ) {
        guard !elements.isEmpty else {
            text += open + close
            return
        }
        guard expandedLevels > 0 else {
            text += open
            for (index, element) in elements.enumerated() {
                if index > 0 { text += ", " }
                writeElement(element, &text, indent, 0)
            }
            text += close
            return
        }
        let inner = indent + "  "
        text += open + "\n"
        for (index, element) in elements.enumerated() {
            text += inner
            writeElement(element, &text, inner, expandedLevels - 1)
            text += index < elements.count - 1 ? ",\n" : "\n"
        }
        text += indent + close
    }

    private static func writeQuoted(_ string: String, to text: inout String) {
        text += "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": text += "\\\""
            case "\\": text += "\\\\"
            case "\n": text += "\\n"
            case "\r": text += "\\r"
            case "\t": text += "\\t"
            case _ where scalar.value < 0x20: text += String(format: "\\u%04x", scalar.value)
            default: text.unicodeScalars.append(scalar)
            }
        }
        text += "\""
    }
}

let isoDate = Date.ISO8601FormatStyle()
