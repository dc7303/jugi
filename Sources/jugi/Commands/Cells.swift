import Foundation

/// The widest a cell of free text may be in a table, in terminal columns. A cell cut to fit ends in "…", and the
/// command then names the command that prints the whole text.
enum CellWidth {
    /// OUTCOME of jugi runs and jugi show. The other columns of jugi runs take 65, so a row fits in 120.
    static let outcome = 55
    /// LAST RUN of jugi list. It fits every name that jugi itself gives a block, the longest text being
    /// "blocked on Claude Code permissions (permission)", so only a name that an agent reported or a long precheck is cut.
    static let lastRun = 48
    /// AGENT of jugi list: the agent with a model name of about 20 characters.
    static let agent = 30
}

/// `text` as one line of at most `width` columns. Control characters and runs of white space become one space, and
/// a text that is still wider is cut and ends in "…".
func cell(_ text: String, width: Int) -> (text: String, cut: Bool) {
    var line = ""
    var space = false
    for character in text {
        if character.isWhitespace || character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            space = !line.isEmpty
        } else {
            if space { line.append(" ") }
            space = false
            line.append(character)
        }
    }
    guard displayWidth(line) > width else { return (line, false) }
    var kept = ""
    var used = 0
    withUTF8Locale {
        for character in line {
            used += columns(of: character)
            if used > width - 1 { break }
            kept.append(character)
        }
    }
    while kept.last == " " { kept.removeLast() }
    return (kept + "…", true)
}

/// The terminal columns that `text` takes: two for a wide character such as a Hangul syllable, a CJK ideograph, or an
/// emoji, and none for a combining mark.
func displayWidth(_ text: String) -> Int {
    if text.utf8.allSatisfy({ $0 < 0x80 }) { return text.utf8.count }
    return withUTF8Locale { text.reduce(0) { $0 + columns(of: $1) } }
}

/// Call it inside `withUTF8Locale`.
private func columns(of character: Character) -> Int {
    let scalars = character.unicodeScalars
    if scalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) { return 2 }
    let width = wcwidth(wchar_t(scalars.first!.value))
    return width < 0 ? 1 : Int(width)
}

/// wcwidth knows the width of a character outside ASCII only in a UTF-8 locale, and a command runs in the "C" locale.
nonisolated(unsafe) private let utf8Locale = newlocale(LC_CTYPE_MASK, "UTF-8", nil)

private func withUTF8Locale<T>(_ body: () -> T) -> T {
    let previous = uselocale(utf8Locale)
    defer { uselocale(previous) }
    return body()
}
