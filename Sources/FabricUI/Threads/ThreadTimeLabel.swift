package import FabricSync
internal import FabricStrings
package import Foundation

/// The time beside a sender in a thread's view (DESIGN C54), as Slack's thread pane writes it (its `THREAD_DETAIL_VIEW`
/// format, run on the reference Slack 2026-12-05): "Today at 3:28 PM", "Yesterday at 3:28 PM", the weekday within the
/// past week ("Wednesday at 3:28 PM"), then the short month and day ("Nov 27th at 3:28 PM") and the year before this one
/// ("Oct 31st, 2025 at 3:28 PM"). The day an ordinal in English with the Gregorian calendar as Slack writes it; another
/// language or calendar its own abbreviated month and day. Slack's "Just now" and "5 minutes ago" for the past hour are
/// left out, since a server's timestamp is never compared with the clock: a message of the past hour is "Today at".
/// Without a known day, or for a day after today, it is the time alone, as the main timeline shows it.
///
/// ```swift
/// ThreadTimeLabel.text(time: header.time, day: header.day, today: context.today, locale: context.locale)
/// // "Yesterday at 3:28 PM"
/// ```
nonisolated package enum ThreadTimeLabel {
    /// The label of a message sent at `time` on `day` when the current day is `today`, in `locale`.
    package static func text(time: String, day: DayStamp?, today: TranscriptToday, locale: Locale) -> String {
        guard case .known(let current) = today, let day, let days = DayDividerLabel.days(from: day, to: current), days >= 0,
            let date = DayDividerLabel.date(of: day), let now = DayDividerLabel.date(of: current)
        else {
            return time
        }
        switch days {
        case 0:
            return L10n.threadCardTimeToday(time: time)
        case 1:
            return L10n.threadCardTimeYesterday(time: time)
        case 2..<7:
            return L10n.threadCardTimeOnDay(day: date.formatted(style(in: locale).weekday(.wide)), time: time)
        default:
            return L10n.threadCardTimeOnDay(day: words(of: date, now: now, locale: locale), time: time)
        }
    }

    /// The short month and day of `date`, with its year when `now` is in a later one.
    private static func words(of date: Date, now: Date, locale: Locale) -> String {
        let calendar = DayDividerLabel.shown(in: locale)
        let style = style(in: locale)
        let thisYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        if locale.language.languageCode == .english, calendar.identifier == .gregorian,
            let ordinal = DayDividerLabel.ordinal(calendar.component(.day, from: date), locale: locale)
        {
            let month = date.formatted(style.month(.abbreviated))
            return thisYear ? "\(month) \(ordinal)" : "\(month) \(ordinal), \(date.formatted(style.year()))"
        }
        return thisYear ? date.formatted(style.month(.abbreviated).day()) : date.formatted(style.month(.abbreviated).day().year())
    }

    /// An empty format style in `locale`'s calendar, in UTC like the stamps' dates, which the fields are added to.
    private static func style(in locale: Locale) -> Date.FormatStyle {
        let calendar = DayDividerLabel.shown(in: locale)
        return Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }
}
