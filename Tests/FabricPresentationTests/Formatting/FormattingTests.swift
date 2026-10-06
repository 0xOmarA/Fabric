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
}
