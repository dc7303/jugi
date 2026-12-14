public struct JobID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(_ rawValue: String) throws {
        let bytes = rawValue.utf8
        guard (1...63).contains(bytes.count), bytes.first != UInt8(ascii: "-"),
              bytes.allSatisfy({ $0.isDigit || $0.isLowercase || $0 == UInt8(ascii: "-") })
        else { throw JugiError.invalidJobID(rawValue) }
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    public static func < (lhs: JobID, rhs: JobID) -> Bool { lhs.rawValue < rhs.rawValue }
}

// Byte checks instead of regex literals: a regex literal compiles on every evaluation, and `jugi list` checks every run folder name.
extension UInt8 {
    var isDigit: Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(self) }
    var isLowercase: Bool { (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(self) }
    var isUppercase: Bool { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(self) }
}
