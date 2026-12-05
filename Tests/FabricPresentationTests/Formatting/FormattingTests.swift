import FabricCore
import FabricPresentation
import FabricSync
import Foundation
import Testing

/// Formatters (ES 1.8.13): room titles from DC's display names, badge counts, and days in the user's time zone.
@Suite
struct FormattingTests {
    /// Names and aliases render as they are, heroes without others join in the locale's list form, and the forms that
    /// need Fabric's own sentence stay structured.
    @Test func roomTitlesRenderNamesAndKeepSentencesStructured() throws {
        // Arrange
        let locale = Locale(identifier: "en_US")
        let alice = UserText("Alice")
        let bob = UserText("Bob")

        // Act
        let named = RoomTitle(.named(UserText("Lounge")), locale: locale)
        let alias = RoomTitle(.alias(try RoomAlias("#lounge:example.org")), locale: locale)
        let heroes = RoomTitle(.heroes([alice, bob], others: 0), locale: locale)
        let crowd = RoomTitle(.heroes([alice, bob], others: 3), locale: locale)
        let empty = RoomTitle(.empty(formerMembers: [alice]), locale: locale)

        // Assert
        #expect(named == .plain(UserText("Lounge")))
        #expect(alias == .plain(UserText("#lounge:example.org")))
        #expect(heroes == .plain(UserText("Alice and Bob")))
        #expect(crowd == .sentence(.heroesAndOthers([alice, bob], others: 3)))
        #expect(empty == .sentence(.emptyRoom(formerMembers: [alice])))
    }

    /// An exact count shows the number in the locale's digits, a lower bound adds a plus sign.
    @Test func badgeCountsShowExactAndAtLeast() {
        // Arrange
        let locale = Locale(identifier: "en_US")

        // Act
        let exact = CountFormatter.text(of: .exact(1_200), locale: locale)
        let atLeast = CountFormatter.text(of: .atLeast(99), locale: locale)

        // Assert
        #expect(exact == "1,200")
        #expect(atLeast == "99+")
    }

    /// One instant falls on different days in Tokyo and Los Angeles, and the formatter computes each day in its own
    /// calendar's time zone.
    @Test func dayStampsFollowTheFormattersTimeZone() throws {
        // Arrange
        let instant = ServerInstant(milliseconds: 1_700_006_400_000 + 3_600_000)
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        var angeles = Calendar(identifier: .gregorian)
        angeles.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))

        // Act
        let tokyoDay = try TimeFormatter(calendar: tokyo, locale: Locale(identifier: "en_US_POSIX")).dayStamp(of: instant)
        let angelesDay = try TimeFormatter(calendar: angeles, locale: Locale(identifier: "en_US_POSIX")).dayStamp(of: instant)

        // Assert
        #expect(tokyoDay == (try DayStamp(year: 2023, month: 11, day: 15)))
        #expect(angelesDay == (try DayStamp(year: 2023, month: 11, day: 14)))
    }

    /// A search result is dated in words, as Slack dates its results, never with a numeric date: the time today,
    /// "Yesterday", "Oct 23rd" two or more days back within the year (the weekday is the list pane's, not a result's),
    /// and "Oct 28th, 2025" in an earlier year; German keeps its own abbreviated month and day.
    @Test func searchResultDatesAreWords() throws {
        // Arrange
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let english = RelativeTimeStyle(formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US")))
        let german = RelativeTimeStyle(formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "de_DE")))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 28, hour: 15)))
        func day(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 10, minute: 2)))
        }

        // Act
        let today = english.resultTime(of: try day(2026, 10, 28), now: now)
        let yesterday = english.resultTime(of: try day(2026, 10, 27), now: now)
        let thisWeek = english.resultTime(of: try day(2026, 10, 23), now: now)
        let thisYear = english.resultTime(of: try day(2026, 3, 1), now: now)
        let earlier = english.resultTime(of: try day(2025, 10, 28), now: now)
        let germanDay = german.resultTime(of: try day(2026, 3, 1), now: now)

        // Assert
        #expect(today == "10:02\u{202F}AM")
        #expect(yesterday == "Yesterday")
        #expect(thisWeek == "Oct 23rd")
        #expect(thisYear == "Mar 1st")
        #expect(earlier == "Oct 28th, 2025")
        #expect(germanDay == "1. März")
        #expect(![today, yesterday, thisWeek, thisYear, earlier].contains { $0.contains("/") })
    }

    /// A DM row's time: the time today, then Yesterday, the weekday within the week, then the month by name with an
    /// ordinal, and the year once it is not this year's.
    @Test func directMessageTimesNameTheDay() throws {
        // Arrange
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let style = RelativeTimeStyle(formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US")))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 28, hour: 15)))
        func day(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 10, minute: 2)))
        }

        // Act
        let today = style.directMessageTime(of: try day(2026, 10, 28), now: now)
        let yesterday = style.directMessageTime(of: try day(2026, 10, 27), now: now)
        let thisWeek = style.directMessageTime(of: try day(2026, 10, 23), now: now)
        let thisYear = style.directMessageTime(of: try day(2026, 3, 5), now: now)
        let earlier = style.directMessageTime(of: try day(2025, 3, 5), now: now)

        // Assert
        #expect(today == "10:02\u{202F}AM")
        #expect(yesterday == "Yesterday")
        #expect(thisWeek == "Friday")
        #expect(thisYear == "March 5th")
        #expect(earlier == "March 5th, 2025")
    }

    /// On the DMs page a direct group with no name lists its people sorted and comma separated; elsewhere, and for a
    /// group with more people than it names, the title stays `RoomTitle`'s.
    @Test func directGroupTitlesListThePeopleOnTheDirectMessagesPage() {
        // Arrange
        let locale = Locale(identifier: "en_US")
        let names = RoomDisplayName.heroes([UserText("Shambu"), UserText("adam"), UserText("Bea")], others: 0)

        // Act
        let direct = DirectGroupTitle.title(names, locale: locale, direct: true)
        let home = DirectGroupTitle.title(names, locale: locale, direct: false)
        let crowd = DirectGroupTitle.title(.heroes([UserText("Bea"), UserText("adam")], others: 2), locale: locale, direct: true)

        // Assert
        #expect(direct == .plain(UserText("adam, Bea, Shambu")))
        #expect(home == RoomTitle(names, locale: locale))
        #expect(crowd == RoomTitle(.heroes([UserText("Bea"), UserText("adam")], others: 2), locale: locale))
    }

    /// A style dates every result with one ordinal formatter, however many dates it words, rather than one per date.
    @Test func resultDatesShareOneOrdinalFormatter() throws {
        // Arrange
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let style = RelativeTimeStyle(formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US")))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 28, hour: 15)))
        let dates = try (1...20).map { day in try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: 10))) }

        // Act
        let words = dates.map { style.resultTime(of: $0, now: now) }
        let copy = style
        let again = copy.resultTime(of: dates[0], now: now)

        // Assert
        #expect(words.first == "Mar 1st")
        #expect(words.last == "Mar 20th")
        #expect(again == "Mar 1st")
        #expect(style.ordinalFormattersMade == 1)
    }
}
