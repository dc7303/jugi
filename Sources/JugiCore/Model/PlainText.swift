import Foundation

/// Text from outside, such as an agent's report or a tool's output, made safe to print in a terminal. Whole ANSI
/// escape sequences are removed, so coloured output reads as plain text. A carriage return before a newline is
/// dropped. Any other control character but newline and tab, a carriage return that is not followed by a newline,
/// a sequence that is cut off, and the characters that change the direction of text become U+FFFD.
public func plainText(_ text: String) -> String {
    let scalars = Array(text.unicodeScalars)
    var plain = String.UnicodeScalarView()
    var index = 0
    while index < scalars.count {
        let scalar = scalars[index]
        index += 1
        switch scalar.value {
        case 0x09, 0x0A:
            plain.append(scalar)
        case 0x0D where index < scalars.count && scalars[index].value == 0x0A:
            continue
        case 0x1B:
            if let end = escapeSequenceEnd(scalars, after: index) { index = end } else { plain.append(replacement) }
        default:
            let unsafe = scalar.properties.generalCategory == .control || scalar.properties.isBidiControl
            plain.append(unsafe ? replacement : scalar)
        }
    }
    return String(plain)
}

private let replacement: Unicode.Scalar = "\u{FFFD}"

/// The index after the escape sequence whose escape character ends just before `start`, or nil when the text does not
/// hold the whole sequence.
private func escapeSequenceEnd(_ scalars: [Unicode.Scalar], after start: Int) -> Int? {
    func value(_ index: Int) -> UInt32? { index < scalars.count ? scalars[index].value : nil }
    var index = start
    switch value(index) {
    case 0x5B?:
        // A control sequence: parameter bytes, intermediate bytes, and one final byte.
        index += 1
        while let byte = value(index), (0x30...0x3F).contains(byte) { index += 1 }
        while let byte = value(index), (0x20...0x2F).contains(byte) { index += 1 }
        guard let final = value(index), (0x40...0x7E).contains(final) else { return nil }
        return index + 1
    case 0x5D?, 0x50?, 0x58?, 0x5E?, 0x5F?:
        // An operating system command or another control string. It ends with BEL or with ESC \.
        index += 1
        while let byte = value(index) {
            switch byte {
            case 0x07: return index + 1
            case 0x1B: return value(index + 1) == 0x5C ? index + 2 : nil
            case 0x00...0x1F, 0x7F: return nil
            default: index += 1
            }
        }
        return nil
    default:
        // Any other escape sequence: intermediate bytes and one final byte.
        while let byte = value(index), (0x20...0x2F).contains(byte) { index += 1 }
        guard let final = value(index), (0x30...0x7E).contains(final) else { return nil }
        return index + 1
    }
}

extension Outcome {
    /// The outcome with every text in it made plain by `plainText`.
    public var plain: Outcome {
        switch self {
        case .succeeded(let summary): .succeeded(summary: plainText(summary))
        case .blocked(let block): .blocked(Block(reason: block.reason, on: plainText(block.on), detail: plainText(block.detail), fix: block.fix.map(plainText)))
        case .failed(let exitCode, let message): .failed(exitCode: exitCode, message: plainText(message))
        case .timedOut, .skipped: self
        }
    }
}
