import Foundation

/// The configuration that a job's `-c key=value` options give Codex, read the way Codex reads them. The key is the
/// text before the first `=`, trimmed, and split at each `.` with nothing trimmed around the dots. The value is TOML,
/// or else the text itself without the quotes around it. Each option sets its key in order, so of two options for one
/// key the last wins, and an inline table replaces the whole table that an earlier option added to.
struct CodexOverrides {
    private(set) var root: [String: TomlValue] = [:]

    /// Sets what one option's text says, and returns its key. Returns nil for a text that Codex refuses.
    @discardableResult
    mutating func apply(_ text: String) -> String? {
        guard let equals = text.firstIndex(of: "=") else { return nil }
        let key = text[..<equals].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        let raw = text[text.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
        var value = TomlValue(parsing: raw) ?? .string(raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))
        // jugi reads no setting below a table in a table, so of a longer key it keeps the part below that, with a table
        // there for what the rest sets. A key of any length then takes three steps.
        var path = key.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        if path.count > 3 {
            path.removeLast()
            value = .table([:])
        }
        root = Self.setting(path[...], to: value, in: root)
        return key
    }

    private static func setting(_ path: ArraySlice<String>, to value: TomlValue, in table: [String: TomlValue]) -> [String: TomlValue] {
        var table = table
        guard let key = path.first else { return table }
        guard path.count > 1 else {
            table[key] = value
            return table
        }
        var inner: [String: TomlValue] = [:]
        if case .table(let existing)? = table[key] { inner = existing }
        table[key] = .table(setting(path.dropFirst(), to: value, in: inner))
        return table
    }
}

/// A TOML value, as far as the settings that jugi reads need one.
indirect enum TomlValue: Equatable {
    case bool(Bool)
    case string(String)
    case array([TomlValue])
    case table([String: TomlValue])
    /// A number or a date.
    case other

    /// The value that all of `text` holds, or nil when `text` is not one TOML value.
    init?(parsing text: String) {
        var reader = TomlReader(rest: Substring(text))
        guard let value = reader.value() else { return nil }
        reader.skipSpace(newlines: true)
        guard reader.rest.isEmpty else { return nil }
        self = value
    }
}

/// Reads TOML values: strings, booleans, arrays, inline tables, and numbers and dates as `other`. Like Codex's reader,
/// it reads at most 80 arrays and inline tables inside one another, and keys of at most 80 parts, and it takes comments,
/// and line breaks in an inline table.
private struct TomlReader {
    var rest: Substring
    /// The arrays and inline tables that the reader is in.
    var depth = 0
    private static let deepest = 80
    /// jugi reads what at most two arrays and inline tables of a value hold, so a deeper one is kept empty. Swift frees
    /// a value one level at a time on the stack, and the deepest value that Codex reads, 80 inline tables each with a
    /// key of 80 parts, would be too deep to free.
    private static let kept = 2

    /// Skips spaces, tabs, and a comment to the end of its line, and with `newlines` line breaks too.
    mutating func skipSpace(newlines: Bool) {
        while let character = rest.first {
            if character == "#" {
                rest = rest.drop { !$0.isNewline }
            } else if character == " " || character == "\t" || (newlines && character.isNewline) {
                rest.removeFirst()
            } else {
                return
            }
        }
    }

    mutating func value() -> TomlValue? {
        switch rest.first {
        case "\""?: basicString(multiline: rest.hasPrefix("\"\"\"")).map(TomlValue.string)
        case "'"?: literalString(multiline: rest.hasPrefix("'''")).map(TomlValue.string)
        case "["?: array()
        case "{"?: table()
        default: bare()
        }
    }

    private mutating func bare() -> TomlValue? {
        let token = rest.prefix { $0.isLetter || $0.isNumber || "+-_.:".contains($0) }
        guard !token.isEmpty else { return nil }
        rest.removeFirst(token.count)
        if token == "true" || token == "false" { return .bool(token == "true") }
        let unsigned = token.drop { $0 == "+" || $0 == "-" }
        return unsigned.first?.isNumber == true || unsigned == "inf" || unsigned == "nan" ? .other : nil
    }

    /// A string in `"`, with TOML's escapes, or in `\"\"\"`, which may also hold line breaks and up to two `"` in a row. A
    /// line break right after `\"\"\"` is left out, and so is a `\` at the end of a line with the space and line breaks
    /// after it.
    private mutating func basicString(multiline: Bool) -> String? {
        let quote: Character = "\""
        rest.removeFirst(multiline ? 3 : 1)
        if multiline, rest.first?.isNewline == true { rest.removeFirst() }
        var text = ""
        while let character = rest.first {
            if character == quote, let ending = closing(quote, multiline: multiline) {
                return ending.map { text + $0 }
            }
            rest.removeFirst()
            switch character {
            case "\\":
                let space = rest.prefix { $0 == " " || $0 == "\t" }
                if multiline, rest.dropFirst(space.count).first?.isNewline == true {
                    rest = rest.drop { $0 == " " || $0 == "\t" || $0.isNewline }
                    continue
                }
                guard let scalar = escape() else { return nil }
                text.unicodeScalars.append(scalar)
            case _ where character.isNewline && !multiline:
                return nil
            default:
                text.append(character)
            }
        }
        return nil
    }

    /// A string in `'`, or in `'''`, which may also hold line breaks and up to two `'` in a row. A line break right after
    /// `'''` is left out. Neither has escapes.
    private mutating func literalString(multiline: Bool) -> String? {
        let quote: Character = "'"
        rest.removeFirst(multiline ? 3 : 1)
        if multiline, rest.first?.isNewline == true { rest.removeFirst() }
        var text = ""
        while let character = rest.first {
            if character == quote, let ending = closing(quote, multiline: multiline) {
                return ending.map { text + $0 }
            }
            guard multiline || !character.isNewline else { return nil }
            text.append(character)
            rest.removeFirst()
        }
        return nil
    }

    /// At a `quote` in a string: nil when it does not close the string, or else the quotes that end the string's text,
    /// which is nil when there are too many. Three quotes close a string of more than one line, and the one or two
    /// right before them end its text.
    private mutating func closing(_ quote: Character, multiline: Bool) -> String?? {
        guard multiline else {
            rest.removeFirst()
            return .some("")
        }
        let quotes = rest.prefix { $0 == quote }.count
        guard quotes >= 3 else { return nil }
        rest.removeFirst(quotes)
        return .some(quotes <= 5 ? String(repeating: quote, count: quotes - 3) : nil)
    }

    /// The character that an escape stands for, read after its `\`, or nil when TOML has no such escape.
    private mutating func escape() -> Unicode.Scalar? {
        switch rest.popFirst() {
        case "\""?: return "\""
        case "\\"?: return "\\"
        case "n"?: return "\n"
        case "t"?: return "\t"
        case "r"?: return "\r"
        case "b"?: return "\u{8}"
        case "f"?: return "\u{C}"
        case let letter? where letter == "u" || letter == "U":
            let count = letter == "u" ? 4 : 8
            let digits = rest.prefix(count)
            guard digits.count == count, digits.allSatisfy(\.isHexDigit), let scalar = UInt32(digits, radix: 16).flatMap(Unicode.Scalar.init) else { return nil }
            rest.removeFirst(count)
            return scalar
        default:
            return nil
        }
    }

    /// An array, whose values may be on several lines and end with a comma.
    private mutating func array() -> TomlValue? {
        rest.removeFirst()
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.deepest else { return nil }
        var items: [TomlValue] = []
        while true {
            skipSpace(newlines: true)
            if rest.first == "]" {
                rest.removeFirst()
                return .array(items)
            }
            guard let item = value() else { return nil }
            if depth <= Self.kept { items.append(item) }
            skipSpace(newlines: true)
            if rest.first == "," {
                rest.removeFirst()
            } else if rest.first != "]" {
                return nil
            }
        }
    }

    /// An inline table, whose keys may be dotted. Like Codex's reader, it takes line breaks and comments between its
    /// parts, and a comma after its last pair. A dotted key adds to a table that an earlier dotted key of this table
    /// made, and to no other value.
    private mutating func table() -> TomlValue? {
        rest.removeFirst()
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.deepest else { return nil }
        var table: [String: TomlValue] = [:]
        var made: Set<ArraySlice<String>> = []
        while true {
            skipSpace(newlines: true)
            if rest.first == "}" {
                rest.removeFirst()
                return .table(depth <= Self.kept ? table : [:])
            }
            guard let path = key() else { return nil }
            skipSpace(newlines: true)
            guard rest.popFirst() == "=" else { return nil }
            skipSpace(newlines: true)
            guard let item = value() else { return nil }
            let tables = (1..<path.count).map { path[..<$0] }
            guard tables.allSatisfy({ made.contains($0) || Self.value(at: $0, in: table) == nil }),
                  let updated = Self.inserting(item, at: path[...], into: table) else { return nil }
            made.formUnion(tables)
            table = updated
            skipSpace(newlines: true)
            switch rest.popFirst() {
            case ","?: continue
            case "}"?: return .table(depth <= Self.kept ? table : [:])
            default: return nil
            }
        }
    }

    /// A key and the space after it, split at its dots.
    private mutating func key() -> [String]? {
        var parts: [String] = []
        while true {
            skipSpace(newlines: false)
            switch rest.first {
            case "\""?:
                guard let part = basicString(multiline: false) else { return nil }
                parts.append(part)
            case "'"?:
                guard let part = literalString(multiline: false) else { return nil }
                parts.append(part)
            default:
                let part = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
                guard !part.isEmpty else { return nil }
                rest.removeFirst(part.count)
                parts.append(String(part))
            }
            skipSpace(newlines: false)
            guard rest.first == "." else { return parts }
            guard parts.count < Self.deepest else { return nil }
            rest.removeFirst()
        }
    }

    /// The value at `path` in `table`, or nil when there is none.
    private static func value(at path: ArraySlice<String>, in table: [String: TomlValue]) -> TomlValue? {
        var value = TomlValue.table(table)
        for key in path {
            guard case .table(let inner) = value, let next = inner[key] else { return nil }
            value = next
        }
        return value
    }

    /// `table` with `value` at `path`, or nil when the path holds a value already.
    private static func inserting(_ value: TomlValue, at path: ArraySlice<String>, into table: [String: TomlValue]) -> [String: TomlValue]? {
        guard let key = path.first else { return nil }
        var table = table
        if path.count == 1 {
            guard table[key] == nil else { return nil }
            table[key] = value
            return table
        }
        var inner: [String: TomlValue] = [:]
        switch table[key] {
        case nil: break
        case .table(let existing)?: inner = existing
        default: return nil
        }
        guard let updated = inserting(value, at: path.dropFirst(), into: inner) else { return nil }
        table[key] = .table(updated)
        return table
    }
}
