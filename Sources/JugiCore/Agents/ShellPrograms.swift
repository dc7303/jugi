/// The programs that bash runs for a shell command, each by its name: the part of its word after the last `/`, without
/// quotes. The program of a simple command is its first word that is not an assignment, such as `FOO=1`, a redirection
/// or its target, such as `2>&1` or `> out.txt`, or a reserved word, such as `if`, `do`, `!`, `{`, or `time` and its
/// `-p`. The words that `for`, `select`, and `case` own, a condition in `[[ ]]`, arithmetic in `(( ))`, and a
/// function's name run nothing, and neither do the lines of a here-document, the text in quotes, or a comment. Bash runs
/// the commands of `$(...)`, backquotes, `<(...)`, and `>(...)` wherever it expands them: outside quotes, in double
/// quotes, and in a here-document whose end word has no quotes. A name that bash expands, as in `$EDITOR`, is left out,
/// since only bash knows it, but a folder that it expands is not, as in `$HOME/bin/tool`.
func shellPrograms(_ command: String) -> [String] {
    var reader = ShellReader(text: Array(command.utf8))
    reader.readCommands()
    return reader.programs
}

private struct ShellReader {
    let text: [UInt8]
    var at = 0
    var programs: [String] = []
    /// The here-documents whose lines start after the next line break.
    var hereDocuments: [HereDocument] = []
    /// How deep in substitutions and quotes the reader is. Past the limit, which no command that an agent writes comes
    /// near, it reads no further, so that its own nesting stays within the stack.
    var nesting: Int

    init(text: [UInt8], nesting: Int = 0) {
        self.text = text
        self.nesting = nesting
    }

    static let nestingLimit = 16

    func peek(_ offset: Int = 0) -> UInt8? {
        at + offset < text.count ? text[at + offset] : nil
    }

    /// Reads commands to the end of the text, or, when `closing`, to the `)` that closes them.
    mutating func readCommands(closing: Bool = false) {
        guard nesting < Self.nestingLimit else {
            at = text.count
            return
        }
        nesting += 1
        defer { nesting -= 1 }
        var position = Position.command
        var frames: [Frame] = []
        while let byte = peek() {
            if case .patterns? = frames.last {
                switch byte {
                case .closeParenthesis:
                    at += 1
                    frames[frames.count - 1] = .clause
                    position = .command
                case .hash:
                    skipComment()
                case .space, .tab, .newline, .pipe, .openParenthesis, .semicolon, .ampersand, .less, .greater:
                    at += 1
                default:
                    if readWord().plain == "esac" {
                        frames.removeLast()
                        position = .arguments
                    }
                }
                continue
            }
            // `<` and `>` start a redirection unless `(` follows, which starts a substitution, and so does `&>`.
            if (byte == .less || byte == .greater) && peek(1) != .openParenthesis || byte == .ampersand && peek(1) == .greater {
                readRedirection()
                if position == .program { position = .arguments }
                continue
            }
            switch byte {
            case .space, .tab:
                at += 1
            case .hash:
                skipComment()
            case .newline:
                at += 1
                readHereDocuments()
                position = .command
            case .semicolon:
                at += 1
                // `;;`, `;&`, and `;;&` end a clause of `case`, and the next clause's patterns follow.
                if peek() == .semicolon || peek() == .ampersand {
                    at += peek() == .semicolon && peek(1) == .ampersand ? 2 : 1
                    if case .clause? = frames.last { frames[frames.count - 1] = .patterns }
                }
                position = .command
            case .ampersand, .pipe:
                at += peek(1) == .ampersand || peek(1) == .pipe ? 2 : 1
                position = .command
            case .openParenthesis where position == .program:
                // `name ()` makes the name a function's, and the command after it is the function's body.
                programs.removeLast()
                at += 1
                skipBlanks()
                if peek() == .closeParenthesis { at += 1 }
                position = .command
            case .openParenthesis where position == .command && peek(1) == .openParenthesis:
                skipBalanced(open: .openParenthesis, close: .closeParenthesis)
                position = .arguments
            case .openParenthesis:
                at += 1
                frames.append(.subshell)
                position = .command
            case .backslash where peek(1) == .newline:
                // A backslash before a line break joins the two lines.
                at += 2
            case .closeParenthesis:
                at += 1
                if case .subshell? = frames.last {
                    frames.removeLast()
                } else if closing {
                    return
                }
                position = .arguments
            default:
                if let end = ioNumberEnd() {
                    at = end
                    continue
                }
                let word = readWord()
                guard position == .command else {
                    position = .arguments
                    continue
                }
                switch word.plain {
                case "if", "then", "elif", "else", "while", "until", "do", "!", "{":
                    break
                case "fi", "done", "}":
                    position = .arguments
                case "esac":
                    if case .clause? = frames.last { frames.removeLast() }
                    position = .arguments
                case "time":
                    skipBlanks()
                    if looking(at: "-p") { at += 2 }
                case "for", "select":
                    skipLoopHeader()
                case "case":
                    skipBlanks()
                    _ = readWord()
                    skipBlanks(newlines: true)
                    if looking(at: "in") { at += 2 }
                    frames.append(.patterns)
                case "[[":
                    skipCondition()
                    position = .arguments
                case "function":
                    skipBlanks()
                    _ = readWord()
                    skipBlanks()
                    if peek() == .openParenthesis {
                        at += 1
                        skipBlanks()
                        if peek() == .closeParenthesis { at += 1 }
                    }
                default:
                    if word.isAssignment { break }
                    guard let program = word.program else {
                        position = .arguments
                        continue
                    }
                    programs.append(program)
                    position = .program
                }
            }
        }
    }

    /// Reads a word: its text without quotes, and whether a part of it is quoted or expands.
    mutating func readWord() -> Word {
        var word = Word()
        while let byte = peek() {
            switch byte {
            case .space, .tab, .newline, .semicolon, .ampersand, .pipe, .closeParenthesis:
                return word
            case .openParenthesis:
                // `name=(...)` assigns an array.
                guard word.opensArray else { return word }
                skipBalanced(open: .openParenthesis, close: .closeParenthesis)
            case .less, .greater:
                guard word.text.isEmpty, !word.quoted, word.expandsAt == nil, peek(1) == .openParenthesis else { return word }
                at += 2
                readCommands(closing: true)
                word.expand()
            case .backslash:
                // A backslash before a line break joins the two lines.
                if let escaped = peek(1), escaped != .newline {
                    word.quoted = true
                    word.append(escaped)
                }
                at += 2
            case .singleQuote:
                word.quoted = true
                at += 1
                while let quoted = peek(), quoted != .singleQuote {
                    word.append(quoted)
                    at += 1
                }
                at += 1
            case .doubleQuote:
                word.quoted = true
                at += 1
                readExpandingText(into: &word, until: .doubleQuote)
            case .dollar:
                readDollar(into: &word, quoted: false)
            case .backquote:
                readBackquoted()
                word.expand()
            default:
                word.append(byte)
                at += 1
            }
        }
        return word
    }

    /// Reads what a `$` starts. In double quotes and here-documents, `$'` and `$"` start no quotes.
    mutating func readDollar(into word: inout Word, quoted: Bool) {
        let next = peek(1) ?? 0
        switch next {
        case .singleQuote where !quoted:
            // In `$'...'`, a backslash makes any character part of the text, a `'` too.
            word.quoted = true
            at += 2
            while let byte = peek(), byte != .singleQuote {
                if byte == .backslash { at += 1 }
                if let byte = peek() { word.append(byte) }
                at += 1
            }
            at += 1
        case .doubleQuote where !quoted:
            word.quoted = true
            at += 2
            readExpandingText(into: &word, until: .doubleQuote)
        case .openParenthesis where peek(2) == .openParenthesis:
            at += 1
            word.expand()
            skipBalanced(open: .openParenthesis, close: .closeParenthesis)
        case .openParenthesis:
            word.expand()
            at += 2
            readCommands(closing: true)
        case .openBrace:
            word.expand()
            at += 1
            skipBalanced(open: .openBrace, close: .closeBrace)
        default:
            if next.isNameCharacter || "@*#?$!-".utf8.contains(next) { word.expand() }
            word.append(.dollar)
            at += 1
        }
    }

    /// Reads text in which bash expands `$` and backquotes, past the byte `end`: the text of double quotes, or, with no
    /// `end`, a here-document's lines, which are all of the reader's text.
    mutating func readExpandingText(into word: inout Word, until end: UInt8?) {
        guard nesting < Self.nestingLimit else {
            at = text.count
            return
        }
        nesting += 1
        defer { nesting -= 1 }
        while let byte = peek() {
            if byte == end {
                at += 1
                return
            }
            switch byte {
            case .backslash:
                let escaped = peek(1) ?? 0
                if escaped == .dollar || escaped == .backquote || escaped == .doubleQuote || escaped == .backslash {
                    word.append(escaped)
                    at += 2
                } else if escaped == .newline {
                    at += 2
                } else {
                    word.append(byte)
                    at += 1
                }
            case .dollar:
                readDollar(into: &word, quoted: true)
            case .backquote:
                readBackquoted()
                word.expand()
            default:
                word.append(byte)
                at += 1
            }
        }
    }

    /// Reads a command in backquotes, in which a backslash before `` ` ``, `$`, or `\` stands for that character.
    mutating func readBackquoted() {
        at += 1
        var command: [UInt8] = []
        while let byte = peek(), byte != .backquote {
            if byte == .backslash, let escaped = peek(1), escaped == .backquote || escaped == .dollar || escaped == .backslash {
                command.append(escaped)
                at += 2
            } else {
                command.append(byte)
                at += 1
            }
        }
        at += 1
        var nested = ShellReader(text: command, nesting: nesting + 1)
        nested.readCommands()
        programs += nested.programs
    }

    /// Skips from the `open` at the reader's place to the `close` that matches it, as in `${...}` and `$((...))`, and
    /// reads the substitutions in between.
    mutating func skipBalanced(open: UInt8, close: UInt8) {
        guard nesting < Self.nestingLimit else {
            at = text.count
            return
        }
        nesting += 1
        defer { nesting -= 1 }
        var depth = 0
        var ignored = Word()
        while let byte = peek() {
            switch byte {
            case open:
                depth += 1
                at += 1
            case close:
                depth -= 1
                at += 1
                if depth == 0 { return }
            case .backslash:
                at += 2
            case .singleQuote:
                at += 1
                while let quoted = peek(), quoted != .singleQuote { at += 1 }
                at += 1
            case .doubleQuote:
                at += 1
                readExpandingText(into: &ignored, until: .doubleQuote)
            case .dollar:
                readDollar(into: &ignored, quoted: false)
            case .backquote:
                readBackquoted()
            default:
                at += 1
            }
        }
    }

    /// Reads a redirection's operator and its target, which runs nothing. The target of `<<` or `<<-` is the word that
    /// ends a here-document.
    mutating func readRedirection() {
        // Whether `<<-` drops the tabs at the start of the lines, nil for an operator other than `<<` and `<<-`.
        var stripsTabs: Bool?
        let first = text[at]
        at += 1
        switch (first, peek()) {
        case (.ampersand, _):
            at += peek(1) == .greater ? 2 : 1
        case (.less, .less?) where peek(1) == .less:
            at += 2
        case (.less, .less?):
            at += 1
            stripsTabs = peek() == .dash
            if peek() == .dash { at += 1 }
        case (.less, .ampersand?), (.less, .greater?), (.greater, .greater?), (.greater, .ampersand?), (.greater, .pipe?):
            at += 1
        default:
            break
        }
        skipBlanks()
        let target = readWord()
        if let stripsTabs {
            hereDocuments.append(HereDocument(end: target.text, stripsTabs: stripsTabs, expands: !target.quoted))
        }
    }

    /// Reads the lines of the here-documents that start at the reader's place. Each ends at a line that is exactly its
    /// end word, after the tabs at the line's start for `<<-`, or at the end of the text.
    mutating func readHereDocuments() {
        let documents = hereDocuments
        hereDocuments = []
        for document in documents {
            let start = at
            var end = text.count
            while at < text.count {
                let line = at
                var lineEnd = at
                while lineEnd < text.count, text[lineEnd] != .newline { lineEnd += 1 }
                var first = line
                while document.stripsTabs, first < lineEnd, text[first] == .tab { first += 1 }
                at = min(lineEnd + 1, text.count)
                if text[first..<lineEnd].elementsEqual(document.end) {
                    end = line
                    break
                }
            }
            if document.expands {
                var lines = ShellReader(text: Array(text[start..<end]), nesting: nesting + 1)
                var ignored = Word()
                lines.readExpandingText(into: &ignored, until: nil)
                programs += lines.programs
            }
        }
    }

    /// Skips what `for` and `select` own: the name and the words after `in` up to the `;` or line break before `do`, or
    /// the arithmetic in `(( ))`.
    mutating func skipLoopHeader() {
        skipBlanks()
        if peek() == .openParenthesis {
            return skipBalanced(open: .openParenthesis, close: .closeParenthesis)
        }
        _ = readWord()
        skipBlanks(newlines: true)
        guard looking(at: "in") else { return }
        at += 2
        while let byte = peek() {
            switch byte {
            case .space, .tab:
                at += 1
            case .hash:
                skipComment()
            case .newline, .semicolon, .ampersand, .pipe, .openParenthesis, .closeParenthesis, .less, .greater:
                return
            default:
                _ = readWord()
            }
        }
    }

    /// Skips a condition in `[[ ]]`, whose `&&`, `||`, `<`, `>`, and parentheses are its own.
    mutating func skipCondition() {
        while let byte = peek() {
            switch byte {
            case .space, .tab, .newline, .ampersand, .pipe, .openParenthesis, .closeParenthesis, .less, .greater:
                at += 1
            case .semicolon:
                return
            default:
                if readWord().plain == "]]" { return }
            }
        }
    }

    /// The end of a file descriptor's number at the reader's place, as the `2` of `2>&1`: digits right before `<` or `>`.
    func ioNumberEnd() -> Int? {
        var end = at
        while end < text.count, text[end].isDigit { end += 1 }
        guard end > at, end < text.count, text[end] == .less || text[end] == .greater else { return nil }
        return end
    }

    /// Whether the reader's place holds `word` as a word of its own.
    func looking(at word: String) -> Bool {
        let bytes = Array(word.utf8)
        guard at + bytes.count <= text.count, text[at..<at + bytes.count].elementsEqual(bytes) else { return false }
        guard let after = peek(bytes.count) else { return true }
        return after == .space || after == .tab || after == .newline || after == .semicolon || after == .ampersand
            || after == .pipe || after == .openParenthesis || after == .closeParenthesis || after == .less || after == .greater
    }

    mutating func skipBlanks(newlines: Bool = false) {
        while let byte = peek() {
            if byte == .space || byte == .tab || newlines && byte == .newline {
                at += 1
            } else if byte == .backslash, peek(1) == .newline {
                at += 2
            } else {
                return
            }
        }
    }

    mutating func skipComment() {
        while let byte = peek(), byte != .newline { at += 1 }
    }
}

/// Where the reader is in a command.
private enum Position {
    /// Where a command starts: reserved words and assignments may come first, and the first other word is the program.
    case command
    /// Right after the program, where `(` makes it a function's name.
    case program
    /// After the program, or after the end of a compound command, where no word is a program.
    case arguments
}

/// What the reader is inside, which a `)` may close: a subshell, or the patterns or the commands of a clause of `case`.
private enum Frame {
    case subshell, patterns, clause
}

private struct Word {
    var text: [UInt8] = []
    /// Whether a part of the word is in quotes or after a backslash. A reserved word has none, and bash expands no line
    /// of a here-document whose end word has one.
    var quoted = false
    /// Where in `text` the last part that bash expands starts, nil when it expands none.
    var expandsAt: Int?
    /// How much of `text` comes before the first quoted part, which an assignment's name and `=` are in.
    var unquoted = 0

    mutating func append(_ byte: UInt8) {
        text.append(byte)
        if !quoted { unquoted = text.count }
    }

    /// Notes that bash expands what comes next in the word.
    mutating func expand() {
        expandsAt = text.count
    }

    /// The word, when it has no quotes and expands nothing, as a reserved word.
    var plain: String? {
        quoted || expandsAt != nil ? nil : String(decoding: text, as: UTF8.self)
    }

    /// The name of the program that the word runs: its part after the last `/`, nil when bash expands a part of it.
    var program: String? {
        let start = text.lastIndex(of: .slash).map { $0 + 1 } ?? 0
        guard start < text.count, expandsAt.map({ $0 < start }) ?? true else { return nil }
        return String(decoding: text[start...], as: UTF8.self)
    }

    /// Whether the word assigns a variable: `name=`, `name+=`, `name[...]=`, or `name[...]+=` before any quotes.
    var isAssignment: Bool {
        guard let equals = text.prefix(unquoted).firstIndex(of: .equals) else { return false }
        var name = text[..<equals]
        if name.last == .plus { name = name.dropLast() }
        if name.last == .closeBracket, let open = name.firstIndex(of: .openBracket) { name = name[..<open] }
        guard let first = name.first, !first.isDigit else { return false }
        return name.allSatisfy(\.isNameCharacter)
    }

    /// Whether the word is `name=` or `name+=`, after which `(` starts an array.
    var opensArray: Bool {
        !quoted && expandsAt == nil && text.last == .equals && isAssignment
    }
}

private struct HereDocument {
    /// The line that ends it.
    let end: [UInt8]
    /// Whether its lines lose the tabs at their start, as with `<<-`.
    let stripsTabs: Bool
    /// Whether bash expands its lines, as it does when no part of the end word is quoted.
    let expands: Bool
}

private extension UInt8 {
    static let space = UInt8(ascii: " ")
    static let tab = UInt8(ascii: "\t")
    static let newline = UInt8(ascii: "\n")
    static let semicolon = UInt8(ascii: ";")
    static let ampersand = UInt8(ascii: "&")
    static let pipe = UInt8(ascii: "|")
    static let openParenthesis = UInt8(ascii: "(")
    static let closeParenthesis = UInt8(ascii: ")")
    static let openBrace = UInt8(ascii: "{")
    static let closeBrace = UInt8(ascii: "}")
    static let openBracket = UInt8(ascii: "[")
    static let closeBracket = UInt8(ascii: "]")
    static let less = UInt8(ascii: "<")
    static let greater = UInt8(ascii: ">")
    static let hash = UInt8(ascii: "#")
    static let backslash = UInt8(ascii: "\\")
    static let singleQuote = UInt8(ascii: "'")
    static let doubleQuote = UInt8(ascii: "\"")
    static let backquote = UInt8(ascii: "`")
    static let dollar = UInt8(ascii: "$")
    static let equals = UInt8(ascii: "=")
    static let plus = UInt8(ascii: "+")
    static let dash = UInt8(ascii: "-")
    static let slash = UInt8(ascii: "/")

    /// A letter, a digit, or `_`, the characters of a variable's name.
    var isNameCharacter: Bool { isDigit || isLowercase || isUppercase || self == UInt8(ascii: "_") }
}
