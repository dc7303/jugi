import Foundation
import JugiCore
import Testing

/// The next `count` fire times after `start`, as ISO 8601 text.
private func fires(_ expression: String, after start: String, count: Int, in calendar: Calendar = utcCalendar) throws -> [String] {
    let schedule = try CronSchedule(expression)
    var result: [String] = []
    var instant = utc(start)
    while result.count < count, let next = schedule.nextFire(after: instant, in: calendar) {
        result.append(next.formatted(.iso8601))
        instant = next
    }
    return result
}

private func latest(_ expression: String, atOrBefore instant: String, in calendar: Calendar = utcCalendar) throws -> String? {
    try CronSchedule(expression).latestFire(atOrBefore: utc(instant), in: calendar)?.formatted(.iso8601)
}

private let newYork = calendar("America/New_York")

// 2026-12-08 is a Tuesday.
@Test(arguments: [
    ("0,30 9 * * *", ["2026-12-08T09:00:00Z", "2026-12-08T09:30:00Z", "2026-12-09T09:00:00Z"]),
    ("0 9-11 * * *", ["2026-12-08T09:00:00Z", "2026-12-08T10:00:00Z", "2026-12-08T11:00:00Z", "2026-12-09T09:00:00Z"]),
    ("*/20 9 * * *", ["2026-12-08T09:00:00Z", "2026-12-08T09:20:00Z", "2026-12-08T09:40:00Z", "2026-12-09T09:00:00Z"]),
    ("10-30/10 9 * * *", ["2026-12-08T09:10:00Z", "2026-12-08T09:20:00Z", "2026-12-08T09:30:00Z", "2026-12-09T09:10:00Z"]),
    ("45/5 9 * * *", ["2026-12-08T09:45:00Z", "2026-12-08T09:50:00Z", "2026-12-08T09:55:00Z", "2026-12-09T09:45:00Z"]),
    ("0 9 * * 5-6", ["2026-12-11T09:00:00Z", "2026-12-12T09:00:00Z", "2026-12-18T09:00:00Z"]),
    ("0 9 * * 0", ["2026-12-13T09:00:00Z", "2026-12-20T09:00:00Z"]),
    ("0 9 * * 7", ["2026-12-13T09:00:00Z", "2026-12-20T09:00:00Z"]),
    ("0 0 1 3,6 *", ["2027-03-01T00:00:00Z", "2027-06-01T00:00:00Z", "2028-03-01T00:00:00Z"]),
    ("0 0 29 2 *", ["2028-02-29T00:00:00Z", "2032-02-29T00:00:00Z"]),
])
func listsRangesAndSteps(expression: String, expected: [String]) throws {
    #expect(try fires(expression, after: "2026-12-08T08:59:00Z", count: expected.count) == expected)
}

@Test func whenBothDayFieldsAreRestrictedEitherOneMatches() throws {
    // The 15th, or any Monday.
    #expect(try fires("0 9 15 * 1", after: "2026-12-08T10:00:00Z", count: 5) == [
        "2026-12-14T09:00:00Z", "2026-12-15T09:00:00Z", "2026-12-21T09:00:00Z", "2026-12-28T09:00:00Z", "2027-01-04T09:00:00Z",
    ])
    #expect(try fires("0 9 15 * *", after: "2026-12-08T10:00:00Z", count: 2) == ["2026-12-15T09:00:00Z", "2027-01-15T09:00:00Z"])
    #expect(try fires("0 9 * * 1", after: "2026-12-08T10:00:00Z", count: 2) == ["2026-12-14T09:00:00Z", "2026-12-21T09:00:00Z"])
    // A step from '*' leaves the field unrestricted, so both fields must match: odd days that are Mondays.
    #expect(try fires("0 9 */2 * 1", after: "2026-12-08T10:00:00Z", count: 3) == [
        "2026-12-21T09:00:00Z", "2027-01-11T09:00:00Z", "2027-01-25T09:00:00Z",
    ])
}

@Test func nextFireIsStrictlyAfterAndLatestFireIsAtOrBefore() throws {
    #expect(try fires("0 9 * * *", after: "2026-12-08T09:00:00Z", count: 1) == ["2026-12-09T09:00:00Z"])
    #expect(try latest("0 9 * * *", atOrBefore: "2026-12-08T09:00:00Z") == "2026-12-08T09:00:00Z")
    #expect(try latest("0 9 * * *", atOrBefore: "2026-12-08T08:59:59Z") == "2026-12-07T09:00:00Z")
}

@Test func theCalendarDecidesTheTimeZone() throws {
    #expect(try fires("0 9 * * *", after: "2026-12-07T23:00:00Z", count: 1, in: calendar("Asia/Seoul")) == ["2026-12-08T00:00:00Z"])
    #expect(try fires("0 9 * * *", after: "2026-12-07T23:00:00Z", count: 1) == ["2026-12-08T09:00:00Z"])
}

// In New York on 2026-03-08 the clock jumps from 02:00 EST to 03:00 EDT.
@Test func aLocalTimeThatDaylightSavingSkipsDoesNotFire() throws {
    #expect(try fires("30 2 * * *", after: "2026-03-07T12:00:00Z", count: 2, in: newYork) == [
        "2026-03-09T06:30:00Z", "2026-03-10T06:30:00Z",
    ])
    #expect(try fires("0 * * * *", after: "2026-03-08T05:30:00Z", count: 3, in: newYork) == [
        "2026-03-08T06:00:00Z", "2026-03-08T07:00:00Z", "2026-03-08T08:00:00Z",
    ])
    #expect(try latest("30 2 * * *", atOrBefore: "2026-03-08T12:00:00Z", in: newYork) == "2026-03-07T07:30:00Z")
}

// In New York on 2026-11-01 the clock goes from 02:00 EDT back to 01:00 EST, so 01:00 to 01:59 happens twice.
@Test func aLocalTimeThatHappensTwiceFiresOnce() throws {
    #expect(try fires("30 1 * * *", after: "2026-10-31T12:00:00Z", count: 2, in: newYork) == [
        "2026-11-01T05:30:00Z", "2026-11-02T06:30:00Z",
    ])
    #expect(try fires("0 * * * *", after: "2026-11-01T04:30:00Z", count: 3, in: newYork) == [
        "2026-11-01T05:00:00Z", "2026-11-01T07:00:00Z", "2026-11-01T08:00:00Z",
    ])
    #expect(try latest("45 1 * * *", atOrBefore: "2026-11-01T06:30:00Z", in: newYork) == "2026-11-01T05:45:00Z")
    // From 01:30 in the second pass, 01:45 already fired in the first pass, so the next fire is the next day.
    #expect(try fires("45 1 * * *", after: "2026-11-01T06:30:00Z", count: 1, in: newYork) == ["2026-11-02T06:45:00Z"])
    #expect(try latest("0 * * * *", atOrBefore: "2026-11-01T06:59:00Z", in: newYork) == "2026-11-01T05:00:00Z")
    #expect(try latest("0 * * * *", atOrBefore: "2026-11-01T07:00:00Z", in: newYork) == "2026-11-01T07:00:00Z")
}

@Test func aScheduleThatNeverFiresHasNoFireTimes() throws {
    let schedule = try CronSchedule("0 0 30 2 *")
    #expect(schedule.nextFire(after: utc("2026-12-08T00:00:00Z"), in: utcCalendar) == nil)
    #expect(schedule.latestFire(atOrBefore: utc("2026-12-08T00:00:00Z"), in: utcCalendar) == nil)
}

@Test(arguments: [
    ("0 8 * * *", "00 08 * * *", true),
    ("0 8 * * *", "0 8 * * 0-7", true),
    ("0 8 * * *", "0 8 1-31 * 0-6", true),
    ("0 8 * * 0", "0 8 * * 7", true),
    ("0,30 8 * * *", "*/30 8 * * *", true),
    ("0 8 31 * *", "0 8 31 1,3,5,7,8,10,12 *", true),
    ("0 8 * * *", "0 9 * * *", false),
    ("0 8 * * *", "0 8 * * 1-5", false),
    ("0 8 29 2 *", "0 8 28 2 *", false),
    // These differ only on February 29.
    ("0 8 * 2 *", "0 8 1-28 2 *", false),
    // A step from '*' leaves the field unrestricted, so these differ only in the either-day rule.
    ("0 8 */2 * 1", "0 8 1-31/2 * 1", false),
])
func schedulesWrittenDifferentlyCanFireAtTheSameTimes(first: String, second: String, same: Bool) throws {
    #expect(try CronSchedule(first).firesAtTheSameTimes(as: CronSchedule(second)) == same)
    #expect(try CronSchedule(second).firesAtTheSameTimes(as: CronSchedule(first)) == same)
}

@Test(arguments: [
    ("60 * * * *", CronField.minute),
    ("x * * * *", .minute),
    ("1,,2 * * * *", .minute),
    ("*/0 * * * *", .minute),
    ("5-1 * * * *", .minute),
    ("* 24 * * *", .hour),
    ("* * 0 * *", .dayOfMonth),
    ("* * 32 * *", .dayOfMonth),
    ("* * * 13 *", .month),
    ("* * * * 8", .dayOfWeek),
    ("* * * * 1-", .dayOfWeek),
])
func aBadFieldIsNamed(expression: String, field: CronField) {
    let error = #expect(throws: CronError.self) { try CronSchedule(expression) }
    #expect(error?.field == field)
    #expect(error?.description.contains("\(field.name) field") == true)
}

@Test func anExpressionNeedsFiveFields() {
    let error = #expect(throws: CronError.self) { try CronSchedule("0 9 * *") }
    #expect(error?.field == nil)
    #expect(error?.description.hasPrefix("'0 9 * *' has 4 fields,") == true)
    let one = #expect(throws: CronError.self) { try CronSchedule("0") }
    #expect(one?.description.hasPrefix("'0' has 1 field,") == true)
}

@Test func aCronShortcutIsNamedAsOneWithTheFiveFieldsToWriteInstead() {
    let error = #expect(throws: CronError.self) { try CronSchedule("@daily") }
    #expect(error?.field == nil)
    #expect(error?.description == "jugi does not read cron shortcuts such as '@daily'. Write the five fields instead: minute, hour, day of month, month, and day of week, such as '0 9 * * *' for every day at 09:00.")
}

@Test(arguments: [
    ("0 9 * * MON", "Write days as numbers: 0 or 7 for Sunday, 1 for Monday, through 6 for Saturday."),
    ("0 9 * * 1-fri", "Write days as numbers: 0 or 7 for Sunday, 1 for Monday, through 6 for Saturday."),
    ("0 9 * JAN *", "Write months as numbers: 1 for January through 12 for December."),
    ("0 x * * *", "Use a number from 0 to 23."),
])
func aValueThatIsNotANumberSaysHowToWriteIt(expression: String, hint: String) {
    let error = #expect(throws: CronError.self) { try CronSchedule(expression) }
    #expect(error?.description.hasSuffix("is not a number. \(hint)") == true, "\(String(describing: error))")
}

@Test func presetsAndSpacing() throws {
    #expect(try CronSchedule.daily(at: TimeOfDay(parsing: "07:05")).expression == "5 7 * * *")
    #expect(try CronSchedule.weekdays(at: TimeOfDay(parsing: "9:30")).expression == "30 9 * * 1-5")
    #expect(CronSchedule.hourly.expression == "0 * * * *")
    #expect(try CronSchedule("  0   9 *\t* * ").expression == "0 9 * * *")
    for bad in ["24:00", "9:5", "09:60", "nine"] {
        #expect(throws: JugiError.invalidTimeOfDay(bad)) { try TimeOfDay(parsing: bad) }
    }
}
