package import FabricCore
package import FabricOrdering
package import Foundation
internal import Synchronization

/// The relative times Messages shows, in the user's locale, calendar and time zone (DESIGN.md C4, C7, D18; ES 1.8.13).
///
/// `listTime` labels a conversation row: the time today, "Yesterday", the weekday within the last six days, then a
/// short numeric date ("9/27/26"). `timeLine` labels a date line in the transcript: "Today 8:42 AM", "Yesterday
/// 10:12 AM", "Saturday 1:38 AM" within six days, "Fri, Aug 28 at 11:30 AM" within the year and "Aug 14, 2025 at
/// 9:41 AM" before it. The words for today and yesterday and the " at " joiner come from the locale's relative-date
/// rules, so de_DE, ja_JP and ar_EG get their own forms; en_US gives the strings above.
///
/// Times are display-only (backbone 3.7): `now` is the presentation clock, injected so tests and the render harness
/// fix it.
///
/// ```swift
/// let style = RelativeTimeStyle(formatter: clock.formatter)
/// row.time = style.listTime(of: item.timestamp, now: Date())
/// line.text = style.timeLine(of: message.originTimestamp, now: Date())
/// ```
nonisolated package struct RelativeTimeStyle: Sendable, KeyedEquatable {
    /// The calendar, time zone and locale the times are formatted in.
    package let formatter: TimeFormatter
    /// The ordinal words of the style's locale ("28th"), one formatter for every result date the style dates.
    private let ordinals: OrdinalWords

    /// A style over `formatter`'s calendar and locale.
    package init(formatter: TimeFormatter) {
        self.formatter = formatter
        ordinals = OrdinalWords(locale: formatter.locale)
    }

    /// Styles over the same calendar and locale are the same style: the formatter is compared, the ordinal cache is not
    /// (`KeyedEquatable` owns the operator).
    package var equalityKey: TimeFormatter {
        formatter
    }

    /// How many ordinal formatters this style made (tests and diagnostics): one at most, however many dates it dates.
    package var ordinalFormattersMade: Int {
        ordinals.made
    }

    /// The day of `date` relative to `now`.
    package func day(of date: Date, now: Date) -> RelativeDay {
        let calendar = formatter.calendar
        let sameYear: RelativeDay = calendar.isDate(date, equalTo: now, toGranularity: .year) ? .thisYear : .earlier
        guard let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day else {
            return sameYear
        }
        switch days {
        case 0: return .today
        case -1: return .yesterday
        case -6 ... -2: return .thisWeek
        default: return sameYear
        }
    }

    /// A conversation row's time (C4).
    package func listTime(of instant: ServerInstant, now: Date) -> String {
        listTime(of: TimeFormatter.date(of: instant), now: now)
    }

    /// A conversation row's time (C4).
    package func listTime(of date: Date, now: Date) -> String {
        switch day(of: date, now: now) {
        case .today: time(of: date)
        case .yesterday: relativeDayName(daysAgo: 1)
        case .thisWeek: weekday(of: date)
        case .thisYear, .earlier: numericDate(of: date)
        }
    }

    /// A search result's time (C64), as Slack dates its results: the time today, the locale's "Yesterday", then the
    /// date in words, "Oct 28th" within this year and "Oct 28th, 2025" before it, never a numeric date. English with the
    /// Gregorian calendar takes Slack's ordinal day; another language or calendar its own abbreviated month and day.
    package func resultTime(of date: Date, now: Date) -> String {
        day(of: date, now: now) == .today ? time(of: date) : resultDay(of: date, now: now)
    }

    /// A search result card's day (the owner's report of 2026-11-24: a card must say which day, not only the time):
    /// the locale's "Today" and "Yesterday", then the date in `resultTime`'s words ("Jun 15th", "Jun 15th, 2025").
    package func resultDay(of date: Date, now: Date) -> String {
        switch day(of: date, now: now) {
        case .today: return relativeDayName(daysAgo: 0)
        case .yesterday: return relativeDayName(daysAgo: 1)
        case .thisWeek, .thisYear, .earlier: return wordDate(of: date, now: now, month: .abbreviated)
        }
    }

    /// A DMs row's date, as Slack's DMs page writes it: the time today, the locale's "Yesterday", the weekday within the
    /// week, then the month in full with Slack's ordinal day ("March 5th", "March 5th, 2025").
    package func directMessageTime(of date: Date, now: Date) -> String {
        switch day(of: date, now: now) {
        case .today: time(of: date)
        case .yesterday: relativeDayName(daysAgo: 1)
        case .thisWeek: weekday(of: date)
        case .thisYear, .earlier: wordDate(of: date, now: now, month: .wide)
        }
    }

    /// The date in words with `month` ("Oct 28th", "October 28th, 2025"): English with the Gregorian calendar takes
    /// Slack's ordinal day; another language or calendar its own month and day.
    private func wordDate(of date: Date, now: Date, month width: Date.FormatStyle.Symbol.Month) -> String {
        let calendar = formatter.calendar
        let thisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
        if formatter.locale.language.languageCode == .english, calendar.identifier == .gregorian, let ordinal = ordinal(calendar.component(.day, from: date)) {
            let month = date.formatted(dateStyle.month(width))
            return thisYear ? "\(month) \(ordinal)" : "\(month) \(ordinal), \(date.formatted(dateStyle.year()))"
        }
        return thisYear ? date.formatted(dateStyle.month(width).day()) : date.formatted(dateStyle.month(width).day().year())
    }

    /// `number` as an ordinal in the style's locale ("28th").
    private func ordinal(_ number: Int) -> String? {
        ordinals.string(number)
    }

    /// A date line's text (C7).
    package func timeLine(of instant: ServerInstant, now: Date) -> String {
        timeLine(of: TimeFormatter.date(of: instant), now: now)
    }

    /// A date line's text (C7).
    package func timeLine(of date: Date, now: Date) -> String {
        switch day(of: date, now: now) {
        case .today: joined(relativeDayName(daysAgo: 0), time(of: date))
        case .yesterday: joined(relativeDayName(daysAgo: 1), time(of: date))
        case .thisWeek: joined(weekday(of: date), time(of: date))
        case .thisYear:
            date.formatted(dateStyle.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        case .earlier:
            date.formatted(dateStyle.month(.abbreviated).day().year().hour().minute())
        }
    }

    /// The time of day, as the system formats it (U+202F before AM and PM in en_US).
    private func time(of date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: formatter.locale, calendar: formatter.calendar, timeZone: formatter.calendar.timeZone))
    }

    /// The weekday's full name, as it stands alone ("Saturday").
    private func weekday(of date: Date) -> String {
        date.formatted(dateStyle.weekday(.wide))
    }

    /// A short numeric date: month, day and a two-digit year in the locale's order ("9/27/26").
    private func numericDate(of date: Date) -> String {
        date.formatted(dateStyle.month(.defaultDigits).day(.defaultDigits).year(.twoDigits))
    }

    /// The locale's word for today or yesterday ("Today", "Yesterday"), capitalised as it begins a line. It comes from
    /// the day offset, never from the real clock, so a fixed presentation clock gives the same word.
    private func relativeDayName(daysAgo: Int) -> String {
        let relative = RelativeDateTimeFormatter()
        relative.locale = formatter.locale
        relative.calendar = formatter.calendar
        relative.dateTimeStyle = .named
        relative.unitsStyle = .full
        relative.formattingContext = .beginningOfSentence
        return relative.localizedString(from: DateComponents(day: 0 &- daysAgo))
    }

    /// A day word and a time, joined as the line shows them.
    private func joined(_ day: String, _ time: String) -> String {
        day + " " + time
    }

    /// An empty format style in this style's locale, calendar and time zone, which the fields are added to.
    private var dateStyle: Date.FormatStyle {
        Date.FormatStyle(
            locale: formatter.locale, calendar: formatter.calendar, timeZone: formatter.calendar.timeZone,
            capitalizationContext: .beginningOfSentence)
    }
}

/// Where a date falls relative to today, as Messages' times distinguish it.
nonisolated package enum RelativeDay: Sendable, Hashable, CaseIterable {
    /// The same calendar day as now.
    case today
    /// The calendar day before.
    case yesterday
    /// Two to six days before (D18: a weekday name "within six days").
    case thisWeek
    /// Earlier in the same year, or later than today.
    case thisYear
    /// A year before this one.
    case earlier
}

/// A locale's ordinal numbers ("28th") from one `NumberFormatter`, made on first use and shared by every copy of the style
/// that holds it; the lock keeps the formatter to one caller at a time.
nonisolated final class OrdinalWords: Sendable {
    /// The locale.
    private let locale: Locale
    /// The formatter once made, and how many were made.
    private let state = Mutex<(words: NumberFormatter?, made: Int)>((nil, 0))

    /// The ordinals of `locale`.
    init(locale: Locale) {
        self.locale = locale
    }

    /// How many formatters were made.
    var made: Int {
        state.withLock { $0.made }
    }

    /// `number` as an ordinal.
    func string(_ number: Int) -> String? {
        state.withLock { state in
            let words: NumberFormatter
            if let made = state.words {
                words = made
            } else {
                words = NumberFormatter()
                words.locale = locale
                words.numberStyle = .ordinal
                state.words = words
                state.made += 1
            }
            return words.string(from: NSNumber(value: number))
        }
    }
}
