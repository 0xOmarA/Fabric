package import FabricComponents
package import FabricPresentation
package import FabricSync
internal import FabricStrings

/// The transcript's unread banner with the app's words and glass tokens.
extension UnreadSinceBar {
    /// The localized transcript banner using the C62 glass tokens.
    package convenience init() {
        self.init(
            markReadTitle: L10n.menuMarkAsRead(), font: FabricFont.font(.jumpPill), ink: FabricColor.color(.glassLabel),
            surface: FabricColor.color(.cardBackground), edge: FabricColor.color(.hairline))
    }

    /// Formats the unread count and the first unread message's timestamp.
    package func show(_ since: UnreadSince, formatter: TimeFormatter, today: DayStamp?) {
        show(text: Self.words(since, formatter: formatter, today: today))
    }

    /// "12 new messages since 9:14 AM": the count ("200+" when the count stopped at its cap) and the time the first
    /// unread message was sent, the time alone when it was sent today and the date with it ("Nov 14 at 9:14 AM")
    /// otherwise.
    package static func words(_ since: UnreadSince, formatter: TimeFormatter, today: DayStamp?) -> String {
        let sentToday = today != nil && (try? formatter.dayStamp(of: since.firstSent)) == today
        let time = sentToday ? formatter.time(of: since.firstSent) : formatter.moment(of: since.firstSent, inTheYearOf: today)
        return since.atLeast
            ? L10n.timelineNewMessagesSinceAtLeast(count: since.count, time: time) : L10n.timelineNewMessagesSince(count: since.count, time: time)
    }
}
