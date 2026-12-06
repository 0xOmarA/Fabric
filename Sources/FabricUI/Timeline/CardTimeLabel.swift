package import FabricPresentation
package import FabricSync
internal import FabricStrings
package import Foundation

/// The time beside a sender on a card that stands apart from its conversation, as Slack's search results and Pins tab
/// write it: the day in `RelativeTimeStyle.resultDay`'s words, " at ", the time ("Today at 4:03 AM", "Yesterday at
/// 8:45 AM", "Dec 4th at 4:14 PM", "Dec 4th, 2025 at 4:14 PM"). Without a known day, or for a day after today, it is
/// the time alone, as the transcript shows it.
///
/// ```swift
/// CardTimeLabel.text(time: header.time, day: header.day, today: context.today, locale: context.locale)
/// // "Dec 4th at 4:14 PM"
/// ```
nonisolated package enum CardTimeLabel {
    /// The label of a message sent at `date`, its time of day `time`, when it is now `now`.
    package static func text(of date: Date, now: Date, time: String, style: RelativeTimeStyle) -> String {
        L10n.searchPageCardTime(date: style.resultDay(of: date, now: now), time: time)
    }

    /// The label of a message sent at `time` on `day` when the current day is `today`, in `locale`.
    package static func text(time: String, day: DayStamp?, today: TranscriptToday, locale: Locale) -> String {
        guard case .known(let current) = today, let day, let days = DayDividerLabel.days(from: day, to: current), days >= 0,
            let date = DayDividerLabel.date(of: day), let now = DayDividerLabel.date(of: current)
        else {
            return time
        }
        // The stamps' dates are noon in UTC, so the style reads their days in that zone.
        let style = RelativeTimeStyle(formatter: TimeFormatter(calendar: DayDividerLabel.shown(in: locale), locale: locale))
        return text(of: date, now: now, time: time, style: style)
    }

    /// Forward…'s card time of a message sent at `time` on `day`: the time today, else the day alone in
    /// `RelativeTimeStyle.resultTime`'s words ("Yesterday", "Dec 4th"); the time alone without a known day.
    package static func stamp(time: String, day: DayStamp?, today: TranscriptToday, locale: Locale) -> String {
        guard case .known(let current) = today, let day, let days = DayDividerLabel.days(from: day, to: current), days > 0,
            let date = DayDividerLabel.date(of: day), let now = DayDividerLabel.date(of: current)
        else {
            return time
        }
        // The stamps' dates are noon in UTC, so the style reads their days in that zone.
        let style = RelativeTimeStyle(formatter: TimeFormatter(calendar: DayDividerLabel.shown(in: locale), locale: locale))
        return style.resultDay(of: date, now: now)
    }
}
