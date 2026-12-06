import FabricSync
import FabricUI
import Foundation
import Testing

/// The time beside a sender on a pinned message's card, as Slack's Pins tab and search results write it.
@MainActor
struct CardTimeLabelTests {
    /// Sunday, December 6, 2026.
    static let today = TranscriptToday.known(try! DayStamp(year: 2026, month: 12, day: 6))

    /// The day goes before the time as on a search result: "Today at", "Yesterday at", then the short month and an
    /// ordinal day even within the week, with the year before this one. Without a known day, or for a day after today,
    /// the time stands alone.
    @Test func timesCarryTheirDayAsSlacksCardsWriteThem() throws {
        // Arrange
        let days = [(2026, 12, 6), (2026, 12, 5), (2026, 12, 4), (2025, 10, 31)]
        let english = Locale(identifier: "en_US")

        // Act
        let labels = try days.map { year, month, day in
            CardTimeLabel.text(time: "4:14 PM", day: try DayStamp(year: year, month: month, day: day), today: Self.today, locale: english)
        }
        let unknownToday = CardTimeLabel.text(time: "4:14 PM", day: try DayStamp(year: 2026, month: 12, day: 4), today: .unknown, locale: english)
        let tomorrow = CardTimeLabel.text(time: "4:14 PM", day: try DayStamp(year: 2026, month: 12, day: 7), today: Self.today, locale: english)

        // Assert
        #expect(
            labels.map(TranscriptRowTests.withoutIsolates) == [
                "Today at 4:14 PM", "Yesterday at 4:14 PM", "Dec 4th at 4:14 PM", "Oct 31st, 2025 at 4:14 PM",
            ])
        #expect(unknownToday == "4:14 PM" && tomorrow == "4:14 PM")
    }

    /// Forward…'s card writes the time for today and the day alone before it, as Slack's does ("Dec 4th"), never
    /// "Today at"; without a known day the time stands alone.
    @Test func forwardsCardWritesTheTimeTodayAndTheDayBefore() throws {
        // Arrange
        let days = [(2026, 12, 6), (2026, 12, 5), (2026, 12, 4), (2025, 10, 31)]
        let english = Locale(identifier: "en_US")

        // Act
        let stamps = try days.map { year, month, day in
            CardTimeLabel.stamp(time: "4:14 PM", day: try DayStamp(year: year, month: month, day: day), today: Self.today, locale: english)
        }
        let unknownToday = CardTimeLabel.stamp(time: "4:14 PM", day: try DayStamp(year: 2026, month: 12, day: 4), today: .unknown, locale: english)

        // Assert
        #expect(stamps.map(TranscriptRowTests.withoutIsolates) == ["4:14 PM", "Yesterday", "Dec 4th", "Oct 31st, 2025"])
        #expect(unknownToday == "4:14 PM")
    }
}
