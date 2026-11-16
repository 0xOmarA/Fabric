package import Foundation

/// What reading a date needs, passed in by the caller and never read from the system inside the parser: the
/// present instant, the person's time zone, and the month and weekday names of the person's language.
///
/// Dates are Gregorian: the ISO forms (`2026-11-16`) are Gregorian by definition and the names are the Gregorian
/// months'. Days run from local midnight to local midnight in `timeZone` (Q12), so a day may last 23 or 25 hours.
///
/// ```swift
/// let context = QueryDateContext(now: clock.now, timeZone: person.timeZone,
///                                localMonthNames: formatter.standaloneMonthSymbols)
/// ```
package struct QueryDateContext: Sendable {
    /// The instant "today" and the month names are counted from.
    package let now: Date
    /// The person's time zone.
    package let timeZone: TimeZone
    /// Month names after `QueryFolding.fold`, English and the person's language, to the month (1 to 12).
    let monthNames: [String: Int]
    /// Weekday names after `QueryFolding.fold`, English and the person's language, to the weekday (1 Sunday).
    let weekdayNames: [String: Int]

    /// A context. `localMonthNames` are the twelve month names of the person's language, January first (such as
    /// `DateFormatter.standaloneMonthSymbols`); `localWeekdayNames` the seven weekday names, Sunday first. Names
    /// of another length are ignored. English full names and abbreviations are always read; a month's name wins
    /// over a weekday's where the two are spelt the same.
    package init(now: Date, timeZone: TimeZone, localMonthNames: [String] = [], localWeekdayNames: [String] = []) {
        self.now = now
        self.timeZone = timeZone
        var months: [String: Int] = [:]
        var weekdays: [String: Int] = [:]
        for (index, names) in Self.englishMonths.enumerated() {
            for name in names {
                months[name] = index + 1
            }
        }
        for (index, names) in Self.englishWeekdays.enumerated() {
            for name in names {
                weekdays[name] = index + 1
            }
        }
        if localMonthNames.count == 12 {
            for (index, name) in localMonthNames.enumerated() where !QueryFolding.fold(name).isEmpty {
                months[QueryFolding.fold(name)] = months[QueryFolding.fold(name)] ?? index + 1
            }
        }
        if localWeekdayNames.count == 7 {
            for (index, name) in localWeekdayNames.enumerated() where !QueryFolding.fold(name).isEmpty {
                weekdays[QueryFolding.fold(name)] = weekdays[QueryFolding.fold(name)] ?? index + 1
            }
        }
        self.monthNames = months
        self.weekdayNames = weekdays.filter { months[$0.key] == nil }
    }

    /// English month names and abbreviations, January first.
    static let englishMonths: [[String]] = [
        ["january", "jan"], ["february", "feb"], ["march", "mar"], ["april", "apr"], ["may"], ["june", "jun"],
        ["july", "jul"], ["august", "aug"], ["september", "sep", "sept"], ["october", "oct"], ["november", "nov"],
        ["december", "dec"],
    ]

    /// English weekday names and abbreviations, Sunday first.
    static let englishWeekdays: [[String]] = [
        ["sunday", "sun"], ["monday", "mon"], ["tuesday", "tue", "tues"], ["wednesday", "wed"],
        ["thursday", "thu", "thur", "thurs"], ["friday", "fri"], ["saturday", "sat"],
    ]

    /// The Gregorian calendar in the person's time zone; the one calendar every date is read in.
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

/// Reads date values (Q12).
enum QueryDates {
    /// The date `text` names, read in `context`.
    static func read(_ text: String, context: QueryDateContext) -> SearchDate {
        let value = value(of: text, context: context)
        return SearchDate(value: value, interval: interval(of: value, context: context))
    }

    /// The form of `text`.
    static func value(of text: String, context: QueryDateContext) -> DateValue {
        let folded = QueryFolding.fold(text)
        switch folded {
        case "today": return .today
        case "yesterday": return .yesterday
        default: break
        }
        if let month = context.monthNames[folded] {
            return .monthName(month)
        }
        if let weekday = context.weekdayNames[folded] {
            return .weekday(weekday)
        }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts[0].count == 4,
            parts.allSatisfy({ !$0.isEmpty && $0.count <= 4 && $0.unicodeScalars.allSatisfy(isASCIIDigit) })
        else {
            return .unreadable(text)
        }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count, parts.dropFirst().allSatisfy({ $0.count <= 2 }) else {
            return .unreadable(text)
        }
        switch numbers.count {
        case 1: return .year(numbers[0])
        case 2: return .month(year: numbers[0], month: numbers[1])
        default: return .day(year: numbers[0], month: numbers[1], day: numbers[2])
        }
    }

    /// The local days `value` covers; nil when it names no real day (`2026-02-30`, month 13, year 0).
    static func interval(of value: DateValue, context: QueryDateContext) -> DateInterval? {
        let calendar = context.calendar
        let today = calendar.dateComponents([.year, .month, .day, .weekday], from: context.now)
        guard let year = today.year, let month = today.month, let day = today.day, let weekday = today.weekday else {
            return nil
        }
        switch value {
        case .day(let y, let m, let d):
            return Self.day(y, m, d, back: 0, calendar: calendar)
        case .month(let y, let m):
            return months(from: (y, m), count: 1, calendar: calendar)
        case .year(let y):
            return months(from: (y, 1), count: 12, calendar: calendar)
        case .today:
            return Self.day(year, month, day, back: 0, calendar: calendar)
        case .yesterday:
            return Self.day(year, month, day, back: 1, calendar: calendar)
        case .weekday(let target):
            return Self.day(year, month, day, back: (weekday - target + 7) % 7, calendar: calendar)
        case .monthName(let target):
            return months(from: (target <= month ? year : year - 1, target), count: 1, calendar: calendar)
        case .unreadable:
            return nil
        }
    }

    /// The local day `back` days before the given one; nil when the given day does not exist.
    private static func day(_ year: Int, _ month: Int, _ day: Int, back: Int, calendar: Calendar) -> DateInterval? {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
            let given = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
        else {
            return nil
        }
        let read = calendar.dateComponents([.year, .month, .day], from: given)
        guard read.year == year, read.month == month, read.day == day,
            let noon = calendar.date(byAdding: .day, value: -back, to: given),
            let next = calendar.date(byAdding: .day, value: 1, to: noon)
        else {
            return nil
        }
        return DateInterval(start: calendar.startOfDay(for: noon), end: calendar.startOfDay(for: next))
    }

    /// `count` local months from the first day of the given month.
    private static func months(from start: (year: Int, month: Int), count: Int, calendar: Calendar) -> DateInterval? {
        guard (1...9999).contains(start.year), (1...12).contains(start.month),
            let noon = calendar.date(from: DateComponents(year: start.year, month: start.month, day: 1, hour: 12)),
            let after = calendar.date(byAdding: .month, value: count, to: noon)
        else {
            return nil
        }
        return DateInterval(start: calendar.startOfDay(for: noon), end: calendar.startOfDay(for: after))
    }

    /// Whether `scalar` is `0` to `9`.
    private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(scalar)
    }
}

extension SearchFilter {
    /// The instants a message's time must lie in for a date filter: `notBefore <= time < before`, either side
    /// open when nil. `before:D` ends where D begins and `after:D` starts where D ended (O2); `on:` and `during:`
    /// are D itself. Nil for other filters and for an unreadable date.
    package var timeBounds: (notBefore: Date?, before: Date?)? {
        guard case .date(let bound, let date) = self, let interval = date.interval else {
            return nil
        }
        switch bound {
        case .before: return (nil, interval.start)
        case .after: return (interval.end, nil)
        case .on, .during: return (interval.start, interval.end)
        }
    }
}
