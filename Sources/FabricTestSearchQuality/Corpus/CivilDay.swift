/// A calendar day in UTC, counted from 1970-01-01, with the conversion to and from year, month and day (Howard
/// Hinnant's `days_from_civil`), so dates in queries (`before:2025-06-01`) and message times agree without a calendar
/// object or a time zone.
package struct CivilDay: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// Days since 1970-01-01.
    package let number: Int

    /// The day `number` days after 1970-01-01.
    package init(number: Int) {
        self.number = number
    }

    /// The day of `year`-`month`-`day`.
    package init(year: Int, month: Int, day: Int) {
        let shifted = month <= 2 ? year - 1 : year
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        number = era * 146_097 + dayOfEra - 719_468
    }

    /// The day holding `milliseconds` since 1970.
    package init(containing milliseconds: Int64) {
        number = Int((milliseconds >= 0 ? milliseconds : milliseconds - Self.millisecondsPerDay + 1) / Self.millisecondsPerDay)
    }

    /// Milliseconds in a day.
    package static let millisecondsPerDay: Int64 = 86_400_000

    /// The first millisecond of the day.
    package var start: Int64 { Int64(number) * Self.millisecondsPerDay }

    /// Year, month (1...12) and day of month (1...31).
    package var civil: (year: Int, month: Int, day: Int) {
        let shifted = number + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex + (monthIndex < 10 ? 3 : -9)
        return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }

    /// `YYYY-MM-DD`.
    package var description: String {
        let (year, month, day) = civil
        return "\(year)-\(Self.twoDigits(month))-\(Self.twoDigits(day))"
    }

    /// `YYYY-MM`.
    package var monthText: String {
        let (year, month, _) = civil
        return "\(year)-\(Self.twoDigits(month))"
    }

    /// The day `days` later.
    package func adding(_ days: Int) -> CivilDay {
        CivilDay(number: number + days)
    }

    /// By number.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.number < rhs.number }

    /// `value` with a leading zero below ten.
    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
