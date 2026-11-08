package import FabricPresentation
package import FabricSync
internal import FabricStrings
package import Foundation

/// The local calendar day the transcript calls "Today", when the composition knows it.
nonisolated package enum TranscriptToday: Sendable, Equatable {
    /// The current local day.
    case known(DayStamp)
    /// Not known: day dividers name every day in full.
    case unknown
}

/// Where the transcript reads the current local day from, so day dividers say "Today" and "Yesterday" (DESIGN C45). The
/// composition gives the day of its clock; a test gives a fixed one.
package protocol TranscriptDayReading: Sendable {
    /// The current local day.
    func today() -> TranscriptToday
}

/// A reader that never knows the day: day dividers name every day in full, with its year.
nonisolated package struct UnknownTranscriptDay: TranscriptDayReading {
    /// A reader.
    package init() {}

    /// Not known.
    package func today() -> TranscriptToday {
        .unknown
    }
}

/// The words of a day divider's pill (DESIGN C45, D18): "Today", "Yesterday", the weekday, month and day within the
/// current year, and the month, day and year before it. Without a known day it is the separator's full date.
///
/// ```swift
/// DayDividerLabel.text(of: separator, today: .known(try DayStamp(year: 2026, month: 10, day: 28)), locale: locale)
/// // "Today" for October 28, "Yesterday" for October 27, "Monday, October 26", "October 26, 2025"
/// ```
nonisolated package enum DayDividerLabel {
    /// The label of `separator` when the current day is `today`, in `locale`.
    package static func text(of separator: DaySeparatorItem, today: TranscriptToday, locale: Locale) -> String {
        guard case .known(let current) = today, let day = date(of: separator.day), let now = date(of: current) else {
            return separator.text
        }
        if separator.day == current {
            return L10n.timelineToday()
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(yesterday, inSameDayAs: day) {
            return L10n.timelineYesterday()
        }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if separator.day.year == current.year {
            return day.formatted(style.weekday(.wide).month(.wide).day())
        }
        return day.formatted(style.month(.wide).day().year())
    }

    /// The Gregorian calendar in UTC that day stamps are turned into dates in, so the label never depends on the Mac's
    /// time zone: the stamp is already the local day.
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return calendar
    }

    /// Noon of `stamp` in the label's calendar.
    private static func date(of stamp: DayStamp) -> Date? {
        calendar.date(from: DateComponents(year: stamp.year, month: stamp.month, day: stamp.day, hour: 12))
    }
}
