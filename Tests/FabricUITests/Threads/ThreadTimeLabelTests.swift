import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricSync
import FabricUI
import Foundation
import Testing

/// The time beside a sender in the thread card (C54), as Slack's thread pane writes it: its `THREAD_DETAIL_VIEW` format,
/// run on the reference Slack on Saturday, December 5, 2026.
@MainActor
struct ThreadTimeLabelTests {
    /// Saturday, December 5, 2026.
    static let today = TranscriptToday.known(try! DayStamp(year: 2026, month: 12, day: 5))

    /// The day goes before the time: "Today at", "Yesterday at", the weekday within the past week, then the short month
    /// and an ordinal day, with the year before this one. Without a known day, or for a day after today, the time stands
    /// alone; another language takes its own month and day.
    @Test func timesCarryTheirDayAsSlacksThreadPaneWritesThem() throws {
        // Arrange
        let days = [(2026, 12, 5), (2026, 12, 4), (2026, 12, 2), (2026, 11, 29), (2026, 11, 28), (2026, 1, 1), (2025, 10, 31)]
        let english = Locale(identifier: "en_US")
        let yesterday = try DayStamp(year: 2026, month: 12, day: 4)

        // Act
        let labels = try days.map { year, month, day in
            ThreadTimeLabel.text(time: "3:28 PM", day: try DayStamp(year: year, month: month, day: day), today: Self.today, locale: english)
        }
        let unknownToday = ThreadTimeLabel.text(time: "3:28 PM", day: yesterday, today: .unknown, locale: english)
        let unknownDay = ThreadTimeLabel.text(time: "3:28 PM", day: nil, today: Self.today, locale: english)
        let tomorrow = ThreadTimeLabel.text(time: "3:28 PM", day: try DayStamp(year: 2026, month: 12, day: 6), today: Self.today, locale: english)
        let german = ThreadTimeLabel.text(
            time: "15:28", day: try DayStamp(year: 2026, month: 11, day: 27), today: Self.today, locale: Locale(identifier: "de_DE"))

        // Assert
        #expect(
            labels.map(TranscriptRowTests.withoutIsolates) == [
                "Today at 3:28 PM", "Yesterday at 3:28 PM", "Wednesday at 3:28 PM", "Sunday at 3:28 PM", "Nov 28th at 3:28 PM", "Jan 1st at 3:28 PM",
                "Oct 31st, 2025 at 3:28 PM",
            ])
        #expect(unknownToday == "3:28 PM" && unknownDay == "3:28 PM" && tomorrow == "3:28 PM")
        #expect(TranscriptRowTests.withoutIsolates(german).hasSuffix(" at 15:28") && !german.contains("th") && german.contains("27"))
    }

    /// The tooltip over a message's time is Slack's: today, yesterday, else the short month and an ordinal day (never the
    /// weekday), with the year before this one, at the time with its seconds; without a known day, the time alone.
    @Test func theTimesTooltipNamesItsDayAndSeconds() throws {
        // Arrange
        let english = Locale(identifier: "en_US")
        let calendar = Calendar.autoupdatingCurrent
        let instant = { (year: Int, month: Int, day: Int) throws -> ServerInstant in
            let date = try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 16, minute: 14, second: 13)))
            return ServerInstant(milliseconds: Int64(date.timeIntervalSince1970 * 1000))
        }
        let days = [(2026, 12, 5), (2026, 12, 4), (2026, 12, 2), (2025, 10, 31)]

        // Act
        let tips = try days.map { year, month, day in
            ThreadTimeLabel.tooltip(of: try instant(year, month, day), day: try DayStamp(year: year, month: month, day: day), today: Self.today, locale: english)
        }
        let unknown = ThreadTimeLabel.tooltip(of: try instant(2026, 12, 4), day: nil, today: Self.today, locale: english)

        // Assert
        let plain = { (text: String) in TranscriptRowTests.withoutIsolates(text).replacingOccurrences(of: "\u{202F}", with: " ") }
        #expect(
            tips.map(plain) == ["Today at 4:14:13 PM", "Yesterday at 4:14:13 PM", "Dec 2nd at 4:14:13 PM", "Oct 31st, 2025 at 4:14:13 PM"], "\(tips)")
        #expect(plain(unknown) == "4:14:13 PM")
    }

    /// Within the past hour the time counts back from the clock's minute as Slack's thread pane does: "Just now" for the
    /// clock minute (and a stamp a little ahead of the clock), then "1 minute ago" and "23 minutes ago"; an hour on, or
    /// without the clock's minute, it names its day again.
    @Test func thePastHourCountsBackInMinutes() {
        // Arrange
        let english = Locale(identifier: "en_US")
        let now = ServerInstant(milliseconds: 1_800_000_000_000)
        let ages: [Int64] = [0, 59_000, 60_000, 22 * 60_000 + 30_000, 59 * 60_000, 60 * 60_000, -30_000]

        // Act
        let labels = ages.map { age in
            ThreadTimeLabel.text(
                time: "3:28 PM", day: try? DayStamp(year: 2026, month: 12, day: 5), today: Self.today, locale: english,
                instant: ServerInstant(milliseconds: now.milliseconds - age), now: now)
        }
        let unknown = ThreadTimeLabel.text(
            time: "3:28 PM", day: try? DayStamp(year: 2026, month: 12, day: 5), today: Self.today, locale: english, instant: now, now: nil)

        // Assert
        #expect(
            labels.map(TranscriptRowTests.withoutIsolates) == [
                "Just now", "1 minute ago", "1 minute ago", "23 minutes ago", "59 minutes ago", "Today at 3:28 PM", "Just now",
            ])
        #expect(TranscriptRowTests.withoutIsolates(unknown) == "Today at 3:28 PM")
    }

    /// A message in the thread card names its day beside its sender, on screen and to VoiceOver, as does the account's own
    /// message while it sends; the same message in the conversation shows the time alone, under its day divider.
    @Test func theThreadCardsRowsNameTheirDay() throws {
        // Arrange
        let message = try TranscriptRowTests.message("$0", from: TranscriptRowTests.alice, at: 0).withHeader {
            $0.day = try? DayStamp(year: 2026, month: 12, day: 4)
        }
        var echo = try TranscriptRowTests.echo("sending", phase: .sending, at: 0)
        if case .outgoing(var outgoing) = echo.content, let stamp = outgoing.stamp {
            outgoing.stamp = EchoStamp(instant: stamp.instant, time: stamp.time, day: try DayStamp(year: 2026, month: 12, day: 5))
            echo = TimelineItem(id: echo.id, content: .outgoing(outgoing))
        }
        let thread = TimelineRowContext(
            backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: TranscriptRowTests.locale, thread: .thread(root: try EventId("$root")),
            today: Self.today)
        let main = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: TranscriptRowTests.locale, today: Self.today)
        func time(of item: TimelineItem, in context: TimelineRowContext) -> String? {
            TimelineRowLines.drawing(for: item, width: 400, height: 60, context: context, reveal: .resting).time.map { TranscriptRowTests.withoutIsolates($0.text) }
        }

        // Act
        let inThread = time(of: message, in: thread)
        let inConversation = time(of: message, in: main)
        let sending = time(of: echo, in: thread)
        let spoken = TranscriptRowTests.withoutIsolates(TimelineRowDescription(item: message, context: thread).label)
        let spokenInConversation = TranscriptRowTests.withoutIsolates(TimelineRowDescription(item: message, context: main).label)

        // Assert
        #expect(inThread == "Yesterday at 9:00 AM")
        #expect(inConversation == "9:00 AM")
        #expect(sending == "Today at 9:00 AM")
        #expect(spoken.hasPrefix("Alice, Yesterday at 9:00 AM, "), "\(spoken)")
        #expect(spokenInConversation.hasPrefix("Alice, 9:00 AM, "), "\(spokenInConversation)")
    }
}
