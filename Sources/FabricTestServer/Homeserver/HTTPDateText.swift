package import FabricCore

/// The `Date` header text of a server instant in the IMF-fixdate form (RFC 9110 5.6.7), `Sun, 06 Nov 1994 08:49:37
/// GMT`, computed from the instant alone: no formatter, locale or calendar of the machine takes part, so the header
/// is the same on every run and in every locale.
package enum HTTPDateText {
    /// The day names, Monday first, as RFC 9110 spells them.
    private static let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    /// The month names, January first.
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// The header text of `instant`, to the second (milliseconds are dropped, as the header carries none).
    package static func format(_ instant: ServerInstant) -> String {
        let seconds = floorDivide(instant.milliseconds, 1000)
        let dayNumber = floorDivide(seconds, 86_400)
        let secondOfDay = seconds - dayNumber * 86_400
        let civil = CivilDate(daysSinceEpoch: dayNumber)
        // 1970-01-01 was a Thursday: index 3 with Monday at 0.
        let weekday = Int(floorModulo(dayNumber + 3, 7))
        let time = [secondOfDay / 3600, secondOfDay % 3600 / 60, secondOfDay % 60].map { twoDigits($0) }
        return "\(days[weekday]), \(twoDigits(civil.day)) \(months[civil.month - 1]) \(civil.year) "
            + time.joined(separator: ":") + " GMT"
    }

    /// `value` with a leading zero below ten.
    private static func twoDigits(_ value: Int64) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    /// `value / divisor` rounded toward negative infinity.
    private static func floorDivide(_ value: Int64, _ divisor: Int64) -> Int64 {
        let quotient = value / divisor
        return value % divisor < 0 ? quotient - 1 : quotient
    }

    /// `value mod divisor`, never negative.
    private static func floorModulo(_ value: Int64, _ divisor: Int64) -> Int64 {
        let remainder = value % divisor
        return remainder < 0 ? remainder + divisor : remainder
    }
}

/// A proleptic Gregorian date from a day count since 1970-01-01 (H. Hinnant's `civil_from_days`).
private struct CivilDate {
    /// The year.
    let year: Int64
    /// The month, 1 to 12.
    let month: Int
    /// The day of the month, 1 to 31.
    let day: Int64

    /// The date `daysSinceEpoch` days after 1970-01-01.
    init(daysSinceEpoch: Int64) {
        let shifted = daysSinceEpoch + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let monthNumber = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        month = Int(monthNumber)
        year = yearOfEra + era * 400 + (monthNumber <= 2 ? 1 : 0)
    }
}
