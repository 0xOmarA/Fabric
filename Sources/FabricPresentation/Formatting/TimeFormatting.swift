package import FabricCore
package import FabricSync
package import Foundation

/// Dates and times as the timeline, the room list and search show them, in the user's locale, calendar and time
/// zone (ES 1.8.13, I18N-07).
///
/// Server timestamps are display-only (backbone 3.7): they are formatted here and never compared with a clock to
/// decide anything. The calendar a formatter uses is a value, so the item builders compute day separators off the
/// main actor with exactly the calendar the view formats with; `PresentationClockSettings` replaces it when the
/// time zone, the locale or the day changes.
///
/// ```swift
/// let formatter = TimeFormatter(calendar: settings.calendar, locale: settings.locale)
/// cell.time = formatter.time(of: row.originTimestamp)
/// ```
nonisolated package struct TimeFormatter: Sendable, Equatable {
    /// The calendar (with its time zone) days are computed in.
    package let calendar: Calendar
    /// The locale texts are formatted in.
    package let locale: Locale

    /// A formatter over a calendar and a locale.
    package init(calendar: Calendar, locale: Locale) {
        self.calendar = calendar
        self.locale = locale
    }

    /// The formatter of the user's current settings.
    package static var current: TimeFormatter {
        TimeFormatter(calendar: .autoupdatingCurrent, locale: .autoupdatingCurrent)
    }

    /// The date of a server timestamp.
    package static func date(of instant: ServerInstant) -> Date {
        Date(timeIntervalSince1970: Double(instant.milliseconds) / 1_000)
    }

    /// The time of day of `instant`, short (a message's time).
    package func time(of instant: ServerInstant) -> String {
        Self.date(of: instant).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// The full date of `instant` (a day separator).
    package func day(of instant: ServerInstant) -> String {
        Self.date(of: instant).formatted(Date.FormatStyle(date: .complete, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// The date and time of `instant`, abbreviated (search results, room previews older than today).
    package func moment(of instant: ServerInstant) -> String {
        Self.date(of: instant).formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// The date and time of `instant` as Slack writes a moment of this year ("Oct 28 at 10:00 AM"): the year left out
    /// when `instant` falls in the year of `today`, and written ("Oct 28, 2025 at 10:00 AM") when it does not or while
    /// the current day is not known (a message's More actions menu).
    package func moment(of instant: ServerInstant, inTheYearOf today: DayStamp?) -> String {
        guard let today, let day = try? dayStamp(of: instant), day.year == today.year else {
            return moment(of: instant)
        }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day().hour().minute()
        return Self.date(of: instant).formatted(style)
    }

    /// The Gregorian date of the calendar day `instant` falls on in this formatter's time zone, whatever calendar the
    /// user reads dates in: every calendar's day starts at local midnight, and a stamp names that day in one calendar
    /// so day dividers can turn it back into a date and show it in the user's own (Persian, Buddhist, Hebrew…). A date
    /// the Gregorian calendar names no year, month or day for is `outOfRange`.
    package func dayStamp(of instant: ServerInstant) throws(DayStampError) -> DayStamp {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: Self.date(of: instant))
        guard let year = parts.year, let month = parts.month, let day = parts.day else {
            throw .outOfRange
        }
        return try DayStamp(year: year, month: month, day: day)
    }
}

/// Counts as badges show them (ES 1.8.4): an exact count in the user's digits, a lower bound with a plus sign.
nonisolated package enum CountFormatter {
    /// The text of `count` in `locale`.
    package static func text(of count: BadgeCount, locale: Locale) -> String {
        switch count {
        case .exact(let value): value.formatted(IntegerFormatStyle<Int>(locale: locale))
        case .atLeast(let value): value.formatted(IntegerFormatStyle<Int>(locale: locale)) + "+"
        }
    }
}

/// A number a badge shows: exact, or a lower bound when the counts are uncertain (DC 11.3: `atLeast` shows "n+").
nonisolated package enum BadgeCount: Sendable, Hashable {
    /// Exactly this many.
    case exact(Int)
    /// At least this many.
    case atLeast(Int)

    /// The number, exact or a lower bound.
    package var value: Int {
        switch self {
        case .exact(let value), .atLeast(let value): value
        }
    }
}
