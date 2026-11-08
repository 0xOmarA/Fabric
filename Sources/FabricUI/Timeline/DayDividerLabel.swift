package import FabricPresentation
package import FabricSync
internal import FabricStrings
package import Foundation
internal import SwiftUI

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

/// The composition's day reader (DESIGN C45): the local day of the clock's wall time in the calendar, read at every
/// frame that asks, and observable: when the system says the calendar day or the time zone changed
/// (`NSCalendarDayChanged`, `NSSystemTimeZoneDidChange`) it reads the day again and tells observers, so the timeline
/// asks for a frame and its dividers turn "Today" into "Yesterday" at midnight without a timer of their own.
///
/// ```swift
/// TimelineEnvironment(..., today: ClockTranscriptDay())
/// ```
package final class ClockTranscriptDay: TranscriptDayReading, Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The wall clock the day is read from.
    private let clock: any EchoClock
    /// The calendar (and time zone) the day is computed in.
    private let calendar: Calendar
    /// The day read last.
    private var current: TranscriptToday
    /// The observation of the system's day and time-zone changes, ended with the reader.
    private var observation: NotificationObservation?

    /// A reader of `clock`'s day in `calendar`, refreshed by `center`'s day and time-zone changes as `delivery` hands
    /// them over: the system's wall clock, the user's calendar and the default centre on the main queue unless a test
    /// gives its own.
    package init(
        clock: any EchoClock = SystemEchoClock(), calendar: Calendar = .autoupdatingCurrent, center: NotificationCenter = .default,
        delivery: NotificationDelivery = .mainQueue
    ) {
        self.clock = clock
        self.calendar = calendar
        current = Self.day(of: clock, in: calendar)
        observation = NotificationObservation(
            center: center, names: [.NSCalendarDayChanged, .NSSystemTimeZoneDidChange], object: nil, delivery: delivery
        ) { [weak self] in
            self?.refresh()
        }
    }

    /// The clock's day now, registered with observation.
    package func today() -> TranscriptToday {
        refresh()
        registrar.access(self, keyPath: \.current)
        return current
    }

    /// Reads the day again and tells observers when it moved.
    package func refresh() {
        let day = Self.day(of: clock, in: calendar)
        guard day != current else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.current) {
            current = day
        }
    }

    /// The day `clock` reads in `calendar`; unknown when the calendar names no year, month or day.
    private static func day(of clock: any EchoClock, in calendar: Calendar) -> TranscriptToday {
        guard let stamp = try? TimeFormatter(calendar: calendar, locale: .current).dayStamp(of: clock.now()) else {
            return .unknown
        }
        return .known(stamp)
    }
}

/// The words of a day divider's pill (DESIGN C45, D18): "Today", "Yesterday", the weekday, month and day within the
/// current year, and the month, day and year before it, the day an ordinal in English as Slack writes it ("Monday,
/// October 26th", "October 26th, 2025"). Without a known day it is the separator's full date.
///
/// ```swift
/// DayDividerLabel.text(of: separator, today: .known(try DayStamp(year: 2026, month: 10, day: 28)), locale: locale)
/// // "Today" for October 28, "Yesterday" for October 27, "Monday, October 26th", "October 26th, 2025"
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
        if locale.language.languageCode == .english, let ordinal = ordinal(separator.day.day, locale: locale) {
            // Slack's own English form (`messages/004`, `owner/02`): "Monday, February 23rd", "December 19th, 2024".
            let month = day.formatted(style.month(.wide))
            if separator.day.year == current.year {
                return "\(day.formatted(style.weekday(.wide))), \(month) \(ordinal)"
            }
            return "\(month) \(ordinal), \(day.formatted(style.year()))"
        }
        if separator.day.year == current.year {
            return day.formatted(style.weekday(.wide).month(.wide).day())
        }
        return day.formatted(style.month(.wide).day().year())
    }

    /// `number` as an ordinal in `locale` ("23rd").
    private static func ordinal(_ number: Int, locale: Locale) -> String? {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: number))
    }

    /// The whole days from `start` to `end`, counted in the label's calendar; nil when either names no date.
    package static func days(from start: DayStamp, to end: DayStamp) -> Int? {
        guard let from = date(of: start), let to = date(of: end) else {
            return nil
        }
        return calendar.dateComponents([.day], from: from, to: to).day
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
