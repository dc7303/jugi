import Foundation

public func localTime(_ date: Date, _ calendar: Calendar) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "EEE yyyy-MM-dd HH:mm"
    return formatter.string(from: date)
}

/// The argument as a person types it in sh, bash, or zsh, so that a pasted command passes it as it is. An argument with
/// a character other than an ASCII letter or digit or one of `@%+=:,./_-` is in single quotes. So is one that starts
/// with `=` or holds `==` or `:=`, because zsh reads `=ls` as the path of the program ls at the start of a word, and with
/// its option MAGIC_EQUAL_SUBST also after the first `=` of a word and after a `:` that follows it.
public func shellQuoted(_ argument: String) -> String {
    let plain = Set("@%+=:,./_-")
    if !argument.isEmpty, !argument.hasPrefix("="), !argument.contains("=="), !argument.contains(":="),
       argument.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || plain.contains($0) }) {
        return argument
    }
    return "'" + argument.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
}

/// The command that passes `words` as they are, each as `shellQuoted` gives it.
public func shellCommand(_ words: [String]) -> String {
    words.map(shellQuoted).joined(separator: " ")
}

/// `text` ending in a full stop, so that another sentence can follow it.
public func sentence(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.last.map { ".!?".contains($0) } == true ? trimmed : trimmed + "."
}
