package import FabricAPI
package import FabricCore

/// Parses HTTP dates (RFC 9110 section 5.6.7) into homeserver instants without a locale or a formatter.
///
/// The `Date` header of a response is the homeserver's clock: `Received.serverDate` comes from it, and a
/// `Retry-After` given as a date is converted against it, never against the local clock (Law 14). Date
/// formatters are forbidden outside the UI targets (lint L4), and protocol data must not depend on the
/// locale (Law 24), so the three formats a recipient must accept are read by hand:
///
/// ```swift
/// HTTPDate.parse("Sun, 06 Nov 1994 08:49:37 GMT")   // IMF-fixdate
/// HTTPDate.parse("Sunday, 06-Nov-94 08:49:37 GMT")  // obsolete RFC 850
/// HTTPDate.parse("Sun Nov  6 08:49:37 1994")        // obsolete asctime
/// ```
package enum HTTPDate {
    /// The homeserver's clock as a response's `Date` header tells it: the latest HTTP date among every `Date` field and
    /// every date of a field's comma-separated list, or `nil` when there is none.
    ///
    /// A proxy in front of the server may add its own `Date` to the server's; Foundation hands a repeated field over as
    /// one value with the values joined by ", " (`Fri, 13 Nov 2026 03:37:56 GMT, Fri, 13 Nov 2026 03:37:57 GMT`), which
    /// is no single date. Each date found counts, and the latest wins: the clocks built on it never move back
    /// (`ObservedHomeserverClock`), and a later clock only makes a session rotate or a deadline end earlier.
    ///
    /// ```swift
    /// HTTPDate.serverDate(in: headers)   // the later of a proxy's and the server's `Date`
    /// ```
    package static func serverDate(in headers: ResponseHeaders) -> ServerInstant? {
        headers.fields.filter { $0.name.lowercased() == "date" }.flatMap { dates(inField: $0.value) }.max()
    }

    /// The HTTP dates of one field value: the value itself when it is one, otherwise each date of its comma-separated
    /// list. An IMF-fixdate or RFC 850 date holds one comma, so a date spans one or two of the list's parts; a part
    /// that starts no date is skipped.
    static func dates(inField value: String) -> [ServerInstant] {
        if let single = parse(value) {
            return [single]
        }
        let parts = value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        var found: [ServerInstant] = []
        var index = parts.startIndex
        while index < parts.endIndex {
            if let date = parse(parts[index]) {
                found.append(date)
                index += 1
            } else if index + 1 < parts.endIndex, let date = parse(parts[index] + "," + parts[index + 1]) {
                found.append(date)
                index += 2
            } else {
                index += 1
            }
        }
        return found
    }

    /// The instant a header value names, or `nil` when it is not an HTTP date.
    package static func parse(_ text: String) -> ServerInstant? {
        let tokens = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let fields: DateFields? =
            switch tokens.count {
            case 6: imfFixdate(tokens)
            case 4: rfc850(tokens)
            case 5: asctime(tokens)
            default: nil
            }
        return fields.flatMap(instant(of:))
    }

    /// `Sun, 06 Nov 1994 08:49:37 GMT`.
    private static func imfFixdate(_ tokens: [String]) -> DateFields? {
        guard tokens[0].hasSuffix(","), tokens[5] == "GMT", let day = Int(tokens[1]), let month = month(tokens[2]),
            let year = Int(tokens[3]), let time = time(tokens[4])
        else {
            return nil
        }
        return DateFields(year: year, month: month, day: day, time: time)
    }

    /// `Sunday, 06-Nov-94 08:49:37 GMT`; a two-digit year below 70 is in this century.
    private static func rfc850(_ tokens: [String]) -> DateFields? {
        let parts = tokens[1].split(separator: "-").map(String.init)
        guard tokens[0].hasSuffix(","), tokens[3] == "GMT", parts.count == 3, let day = Int(parts[0]),
            let month = month(parts[1]), let shortYear = Int(parts[2]), let time = time(tokens[2])
        else {
            return nil
        }
        let year = shortYear < 70 ? 2000 + shortYear : 1900 + shortYear
        return DateFields(year: year, month: month, day: day, time: time)
    }

    /// `Sun Nov  6 08:49:37 1994`.
    private static func asctime(_ tokens: [String]) -> DateFields? {
        guard let month = month(tokens[1]), let day = Int(tokens[2]), let time = time(tokens[3]),
            let year = Int(tokens[4])
        else {
            return nil
        }
        return DateFields(year: year, month: month, day: day, time: time)
    }

    /// The month number of a three-letter English month name.
    private static func month(_ name: String) -> Int? {
        monthNames.firstIndex(of: name).map { $0 + 1 }
    }

    /// `HH:MM:SS`.
    private static func time(_ text: String) -> TimeOfDay? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3, (0...23).contains(parts[0]), (0...59).contains(parts[1]), (0...60).contains(parts[2])
        else {
            return nil
        }
        return TimeOfDay(hour: parts[0], minute: parts[1], second: parts[2])
    }

    /// Milliseconds since the epoch of validated fields; years outside 1970 to 9999 are refused so the
    /// arithmetic can never overflow.
    private static func instant(of fields: DateFields) -> ServerInstant? {
        guard (1970...9999).contains(fields.year), (1...daysIn(month: fields.month, year: fields.year)).contains(fields.day)
        else {
            return nil
        }
        let days = daysSinceEpoch(year: fields.year, month: fields.month, day: fields.day)
        let seconds = days * 86_400 + fields.time.hour * 3_600 + fields.time.minute * 60 + fields.time.second
        return ServerInstant(milliseconds: Int64(seconds) * 1_000)
    }

    /// Days from 1970-01-01 to a civil date (Hinnant's algorithm, proleptic Gregorian calendar).
    private static func daysSinceEpoch(year: Int, month: Int, day: Int) -> Int {
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = shiftedYear / 400
        let yearOfEra = shiftedYear - era * 400
        let shiftedMonth = (month + 9) % 12
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// The length of a month.
    private static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// The month names HTTP dates use.
    private static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
}

/// The fields of a parsed date before validation.
private struct DateFields {
    /// The four-digit year.
    let year: Int
    /// The month, 1 to 12.
    let month: Int
    /// The day of the month as written.
    let day: Int
    /// The time of day.
    let time: TimeOfDay
}

/// Hours, minutes and seconds of a parsed time.
private struct TimeOfDay {
    /// 0 to 23.
    let hour: Int
    /// 0 to 59.
    let minute: Int
    /// 0 to 60 (a leap second is accepted as written).
    let second: Int
}
