package import FabricCore
package import FabricSync
internal import FabricPresentation
internal import FabricStrings
package import Foundation

/// Date and time in the thread browser, and older dates in an open thread.
/// Browsing cards show recency during the first hour. Open conversations use
/// a consistent clock across the transcript and its replies.
///
/// An earlier day is yesterday, a weekday within the past week, or its short
/// month and day, with a year when needed. English uses ordinal days.
///
/// ```swift
/// ThreadTimeLabel.text(time: header.time, day: header.day, today: context.today, locale: context.locale)
/// // "Yesterday at 3:28 PM"
/// ```
nonisolated package enum ThreadTimeLabel {
    /// The label of a message sent at `time` on `day`, at `instant`, when the current day is `today` and the clock's
    /// minute `now`, in `locale`.
    package static func text(
        time: String, day: DayStamp?, today: TranscriptToday, locale: Locale, instant: ServerInstant? = nil, now: ServerInstant? = nil
    ) -> String {
        if let recent = minutesAgo(of: instant, now: now) {
            return recent == 0 ? L10n.threadCardTimeJustNow() : L10n.threadCardTimeMinutesAgo(count: recent)
        }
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

    /// Slack's tooltip over a message's time (`slack-time-tooltip`): today, yesterday, else the short month and day
    /// ("Dec 4th"), at the time with its seconds, "Dec 4th at 4:14:13 PM"; without a known day, the time alone.
    /// Without `seconds`, the time stops at the minute, as Slack's "(edited)" tooltip names the edit.
    package static func tooltip(of instant: ServerInstant, day: DayStamp?, today: TranscriptToday, locale: Locale, seconds: Bool = true) -> String {
        let calendar = Calendar.autoupdatingCurrent
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()
        let time = TimeFormatter.date(of: instant).formatted(seconds ? style.second() : style)
        guard case .known(let current) = today, let day, let days = DayDividerLabel.days(from: day, to: current), days >= 0,
            let date = DayDividerLabel.date(of: day), let now = DayDividerLabel.date(of: current)
        else {
            return time
        }
        switch days {
        case 0: return L10n.threadCardTimeToday(time: time)
        case 1: return L10n.threadCardTimeYesterday(time: time)
        default: return L10n.threadCardTimeOnDay(day: words(of: date, now: now, locale: locale), time: time)
        }
    }

    /// The clock minutes from `instant`'s minute to `now`'s when under an hour, so the label turns with the clock, a
    /// slightly early stamp counting as none; nil otherwise or when either is unknown.
    package static func minutesAgo(of instant: ServerInstant?, now: ServerInstant?) -> Int? {
        guard let instant, let now else {
            return nil
        }
        let minutes = Int(now.milliseconds / 60_000 - instant.milliseconds / 60_000)
        guard minutes >= -1, minutes < 60 else {
            return nil
        }
        return max(minutes, 0)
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
