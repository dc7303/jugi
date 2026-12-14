import Foundation

public enum CronField: Int, CaseIterable, Sendable {
    case minute
    case hour
    case dayOfMonth
    case month
    case dayOfWeek

    public var name: String {
        switch self {
        case .minute: "minute"
        case .hour: "hour"
        case .dayOfMonth: "day-of-month"
        case .month: "month"
        case .dayOfWeek: "day-of-week"
        }
    }

    /// How to write a value of this field, for a value that is not a number.
    var numberHint: String {
        switch self {
        case .month: "Write months as numbers: 1 for January through 12 for December."
        case .dayOfWeek: "Write days as numbers: 0 or 7 for Sunday, 1 for Monday, through 6 for Saturday."
        default: "Use a number from \(bounds.lowerBound) to \(bounds.upperBound)."
        }
    }

    var bounds: ClosedRange<Int> {
        switch self {
        case .minute: 0...59
        case .hour: 0...23
        case .dayOfMonth: 1...31
        case .month: 1...12
        case .dayOfWeek: 0...7
        }
    }
}

public struct CronError: Error, Equatable, Sendable, CustomStringConvertible {
    /// nil when the expression does not have five fields.
    public let field: CronField?
    public let description: String
}

/// A five-field cron expression read in local time: minute, hour, day of month, month, day of week.
public struct CronSchedule: Hashable, Sendable, CustomStringConvertible {
    public let expression: String
    private let minutes: [Int]
    private let hours: [Int]
    private let daysOfMonth: Set<Int>
    private let months: Set<Int>
    private let daysOfWeek: Set<Int>
    private let eitherDayFieldMatches: Bool

    public init(_ expression: String) throws {
        let fields = expression.split(whereSeparator: \.isWhitespace)
        guard fields.count == 5 else {
            let fiveFields = "minute, hour, day of month, month, and day of week"
            if fields.count == 1, fields[0].hasPrefix("@") {
                throw CronError(
                    field: nil,
                    description: "jugi does not read cron shortcuts such as '\(fields[0])'. Write the five fields instead: \(fiveFields), such as '0 9 * * *' for every day at 09:00."
                )
            }
            throw CronError(
                field: nil,
                description: "'\(expression)' has \(fields.count == 1 ? "1 field" : "\(fields.count) fields"), but a cron expression has five: \(fiveFields), such as '0 9 * * 1-5'."
            )
        }
        let values = try zip(CronField.allCases, fields).map { try Self.values(of: $1, in: $0) }
        self.expression = fields.joined(separator: " ")
        minutes = values[0].sorted()
        hours = values[1].sorted()
        daysOfMonth = values[2]
        months = values[3]
        daysOfWeek = values[4]
        // Standard cron: when both day fields are restricted, a day matches if either one does.
        eitherDayFieldMatches = !fields[2].hasPrefix("*") && !fields[4].hasPrefix("*")
    }

    public var description: String { expression }

    /// The first fire time strictly after `instant`, or nil when there is none within eight years.
    public func nextFire(after instant: Date, in calendar: Calendar) -> Date? {
        let clock = LocalClock(timeZone: calendar.timeZone)
        let now = clock.wallTime(of: instant)
        var day = now.date
        for _ in 0..<Self.searchDays {
            if matches(day) {
                for hour in hours where day != now.date || hour >= now.hour {
                    for minute in minutes where day != now.date || (hour, minute) > (now.hour, now.minute) {
                        if let fire = clock.instant(day, hour, minute), fire > instant { return fire }
                    }
                }
            }
            day = day.next()
        }
        return nil
    }

    /// The last fire time at or before `instant`, or nil when there is none within eight years.
    public func latestFire(atOrBefore instant: Date, in calendar: Calendar) -> Date? {
        let clock = LocalClock(timeZone: calendar.timeZone)
        let now = clock.wallTime(of: instant)
        if matches(now.date), let first = clock.instant(now.date, now.hour, now.minute), instant.timeIntervalSince(first) >= 60 {
            // `instant` falls in the second pass through a repeated local hour, so local times
            // later than its own already fired during the first pass.
            var latest: Date?
            search: for hour in hours where hour >= now.hour {
                for minute in minutes where (hour, minute) > (now.hour, now.minute) {
                    guard let fire = clock.instant(now.date, hour, minute) else { continue }
                    if fire > instant { break search }
                    latest = fire
                }
            }
            if let latest { return latest }
        }
        var day = now.date
        for _ in 0..<Self.searchDays {
            if matches(day) {
                for hour in hours.reversed() where day != now.date || hour <= now.hour {
                    for minute in minutes.reversed() where day != now.date || (hour, minute) <= (now.hour, now.minute) {
                        if let fire = clock.instant(day, hour, minute) { return fire }
                    }
                }
            }
            day = day.previous()
        }
        return nil
    }

    /// Whether both fire at the same times, however they are written, such as '0 8 * * *' and '00 08 * * 0-7'.
    public func firesAtTheSameTimes(as other: CronSchedule) -> Bool {
        guard minutes == other.minutes, hours == other.hours else { return false }
        // Every month, day, and weekday that a calendar can show together, February 29 included.
        for month in 1...12 {
            for day in 1...CivilDate(year: 2000, month: month, day: 1).daysInMonth {
                for weekday in 0...6
                where matches(month: month, day: day, weekday: weekday) != other.matches(month: month, day: day, weekday: weekday) {
                    return false
                }
            }
        }
        return true
    }

    private static let searchDays = 366 * 8 + 2

    private func matches(_ day: CivilDate) -> Bool {
        matches(month: day.month, day: day.day, weekday: day.weekday)
    }

    private func matches(month: Int, day: Int, weekday: Int) -> Bool {
        guard months.contains(month) else { return false }
        let dayOfMonth = daysOfMonth.contains(day)
        let dayOfWeek = daysOfWeek.contains(weekday)
        return eitherDayFieldMatches ? dayOfMonth || dayOfWeek : dayOfMonth && dayOfWeek
    }

    private static func values(of text: Substring, in field: CronField) throws -> Set<Int> {
        func invalid(_ problem: String, hint: String? = nil) -> CronError {
            CronError(field: field, description: "The \(field.name) field '\(text)' is not valid: \(problem)." + (hint.map { " \($0)" } ?? ""))
        }
        func number(_ digits: Substring) throws -> Int {
            guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(digits) else {
                throw invalid("'\(digits)' is not a number", hint: field.numberHint)
            }
            return value
        }
        func inBounds(_ value: Int) throws -> Int {
            guard field.bounds.contains(value) else {
                throw invalid("\(value) is outside \(field.bounds.lowerBound)-\(field.bounds.upperBound)")
            }
            return value
        }

        var values = Set<Int>()
        for item in text.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = item.split(separator: "/", omittingEmptySubsequences: false)
            guard !item.isEmpty, parts.count <= 2 else { throw invalid("'\(item)' is not a value, range, or step") }
            var range = field.bounds
            if parts[0] != "*" {
                if let dash = parts[0].firstIndex(of: "-") {
                    let low = try inBounds(number(parts[0][..<dash]))
                    let high = try inBounds(number(parts[0][parts[0].index(after: dash)...]))
                    guard low <= high else { throw invalid("the range \(parts[0]) runs backwards") }
                    range = low...high
                } else {
                    let start = try inBounds(number(parts[0]))
                    range = start...(parts.count == 2 ? field.bounds.upperBound : start)
                }
            }
            let step = try parts.count == 2 ? number(parts[1]) : 1
            guard step >= 1 else { throw invalid("a step must be at least 1") }
            for value in stride(from: range.lowerBound, through: range.upperBound, by: step) {
                values.insert(field == .dayOfWeek && value == 7 ? 0 : value)
            }
        }
        return values
    }
}

public struct TimeOfDay: Hashable, Sendable {
    public let hour: Int
    public let minute: Int

    /// Reads `HH:MM` on a 24-hour clock.
    public init(parsing text: String) throws {
        guard let match = text.wholeMatch(of: #/([0-9]{1,2}):([0-9]{2})/#),
              let hour = Int(match.1), let minute = Int(match.2),
              (0...23).contains(hour), (0...59).contains(minute)
        else { throw JugiError.invalidTimeOfDay(text) }
        self.hour = hour
        self.minute = minute
    }
}

extension CronSchedule {
    public static let hourly = try! CronSchedule("0 * * * *")

    public static func daily(at time: TimeOfDay) -> CronSchedule {
        try! CronSchedule("\(time.minute) \(time.hour) * * *")
    }

    public static func weekdays(at time: TimeOfDay) -> CronSchedule {
        try! CronSchedule("\(time.minute) \(time.hour) * * 1-5")
    }
}

private struct CivilDate: Equatable {
    var year: Int
    var month: Int
    var day: Int

    /// 0 is Sunday.
    var weekday: Int {
        let offsets = [0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4]
        let y = month < 3 ? year - 1 : year
        return (y + y / 4 - y / 100 + y / 400 + offsets[month - 1] + day) % 7
    }

    var daysInMonth: Int {
        switch month {
        case 2: (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    func next() -> CivilDate {
        if day < daysInMonth { return CivilDate(year: year, month: month, day: day + 1) }
        if month < 12 { return CivilDate(year: year, month: month + 1, day: 1) }
        return CivilDate(year: year + 1, month: 1, day: 1)
    }

    func previous() -> CivilDate {
        if day > 1 { return CivilDate(year: year, month: month, day: day - 1) }
        if month > 1 { return CivilDate(year: year, month: month - 1, day: CivilDate(year: year, month: month - 1, day: 1).daysInMonth) }
        return CivilDate(year: year - 1, month: 12, day: 31)
    }
}

private struct LocalClock {
    struct WallTime {
        var date: CivilDate
        var hour: Int
        var minute: Int
    }

    private var calendar = Calendar(identifier: .gregorian)

    init(timeZone: TimeZone) {
        calendar.timeZone = timeZone
    }

    func wallTime(of instant: Date) -> WallTime {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: instant)
        return WallTime(date: CivilDate(year: parts.year!, month: parts.month!, day: parts.day!), hour: parts.hour!, minute: parts.minute!)
    }

    /// The first instant that shows this local time, or nil when a daylight-saving change skips it.
    func instant(_ day: CivilDate, _ hour: Int, _ minute: Int) -> Date? {
        let wanted = DateComponents(year: day.year, month: day.month, day: day.day, hour: hour, minute: minute)
        guard let instant = calendar.date(from: wanted) else { return nil }
        let shown = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: instant)
        guard shown.year == day.year, shown.month == day.month, shown.day == day.day, shown.hour == hour, shown.minute == minute
        else { return nil }
        return instant
    }
}
