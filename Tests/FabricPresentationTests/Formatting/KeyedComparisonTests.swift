import FabricPresentation
import Foundation
import Testing

/// The types that compare through FabricOrdering's keys compare exactly what their own `==` and `<` compared before:
/// a field outside the key never makes two values differ, and every field inside it does.
struct KeyedComparisonTests {
    /// A style over a calendar in UTC and `locale`.
    private static func style(_ locale: String) throws -> RelativeTimeStyle {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        return RelativeTimeStyle(formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: locale)))
    }

    /// Two styles over the same formatter are equal although only one has made its ordinal formatter; another locale
    /// makes another style.
    @Test func relativeTimeStylesCompareTheirFormatterOnly() throws {
        // Arrange
        let used = try Self.style("en_US")
        let fresh = try Self.style("en_US")
        let now = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 10, day: 28, hour: 15)))
        let date = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 10)))

        // Act
        _ = used.resultTime(of: date, now: now)

        // Assert
        #expect(used.ordinalFormattersMade == 1)
        #expect(fresh.ordinalFormattersMade == 0)
        #expect(used == fresh)
        #expect(try Self.style("de_DE") != fresh)
    }

    /// A reading over these parts.
    private static func reading(
        text: String = "from:ali design", caret: Int = 15, place: SearchCaretPlace = .words, terms: [String] = ["design"],
        lastTerm: (text: String, range: Range<Int>)? = ("design", 9..<15), hasConversationFilter: Bool = false
    ) -> SearchTextReading {
        SearchTextReading(text: text, caret: caret, place: place, terms: terms, lastTerm: lastTerm, hasConversationFilter: hasConversationFilter)
    }

    /// Equal parts make equal readings, and each of the seven parts the reading's equality compares makes two readings
    /// differ by itself.
    @Test func searchReadingsCompareEveryPart() {
        // Arrange
        let base = Self.reading()
        let differing = [
            Self.reading(text: "from:ali designs"), Self.reading(caret: 14), Self.reading(place: .nothing), Self.reading(terms: ["designs"]),
            Self.reading(lastTerm: ("desig", 9..<15)), Self.reading(lastTerm: ("design", 9..<14)), Self.reading(lastTerm: nil),
            Self.reading(hasConversationFilter: true),
        ]

        // Act
        let equalToBase = differing.filter { $0 == base }

        // Assert
        #expect(base == Self.reading())
        #expect(equalToBase.isEmpty, "\(equalToBase)")
    }

    /// Frames order and compare by their numbers.
    @Test func frameTicksOrderByNumber() {
        // Arrange
        let ticks = [FrameTick(number: 3), FrameTick(number: 1), FrameTick(number: 2)]

        // Act
        let sorted = ticks.sorted().map(\.number)

        // Assert
        #expect(sorted == [1, 2, 3])
        #expect(FrameTick(number: 1) < FrameTick(number: 2))
        #expect(!(FrameTick(number: 2) < FrameTick(number: 2)))
        #expect(FrameTick(number: 2) == FrameTick(number: 2))
        #expect(FrameTick(number: 2) != FrameTick(number: 3))
    }
}
