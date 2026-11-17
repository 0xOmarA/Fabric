import Foundation
import Testing

@testable import FabricSearch

/// Date values (search spec Q12, choice O2): every form, read in the time zone passed in, midnight to midnight.
/// The present is Monday 2026-11-16, 15:00 in Los Angeles, unless a test says otherwise.
struct QueryDateTests {
    /// The bounds of the only filter of `text`, parsed in `context`.
    private static func bounds(_ text: String, _ context: QueryDateContext) -> [Date?] {
        guard let filter = Clause.onlyFilter(of: SearchQueryParser.parse(text, dates: context)),
            let bounds = filter.timeBounds
        else {
            return []
        }
        return [bounds.notBefore, bounds.before]
    }

    /// O2 and Q12's example: `before:D` ends where D begins and `after:D` starts where D ended, so
    /// `after:2026-08-31 before:2026-09-16` is 1 to 15 September (in daylight time there); `on:D` is D itself.
    /// Deliberate mistake it catches: `before:` including its day.
    @Test func beforeAndAfterLeaveOutTheDateTyped() throws {
        // Arrange
        let context = try LanguageFixture.context()
        let instant = LanguageFixture.instant

        // Act
        let on = Self.bounds("on:2026-11-16", context)
        let before = Self.bounds("before:2026-11-16", context)
        let after = Self.bounds("after:2026-11-16", context)
        let range = SearchQueryParser.parse("after:2026-08-31 before:2026-09-16", dates: context).indexedClauses
            .compactMap { index, clause -> Date? in
                guard case .filter(let filter) = clause.body, let bounds = filter.timeBounds else {
                    return nil
                }
                return index.group == 0 ? bounds.notBefore : bounds.before
            }

        // Assert
        #expect(on == [try instant("2026-11-16T00:00:00-08:00"), try instant("2026-11-17T00:00:00-08:00")])
        #expect(before == [nil, try instant("2026-11-16T00:00:00-08:00")])
        #expect(after == [try instant("2026-11-17T00:00:00-08:00"), nil])
        #expect(range == [try instant("2026-09-01T00:00:00-07:00"), try instant("2026-09-16T00:00:00-07:00")])
    }

    /// Q12: today, yesterday and weekday names (English, abbreviated, any case) are the most recent such day,
    /// today included. Fails if a weekday counts forward, skips today, or `yesterday` is today.
    @Test func relativeDaysCountBackFromToday() throws {
        // Arrange
        let context = try LanguageFixture.context()
        let texts = ["on:today", "on:yesterday", "on:monday", "on:sunday", "on:tuesday", "on:THU", "on:Sat"]

        // Act
        let starts = texts.map { Self.bounds($0, context).first ?? nil }

        // Assert
        let days = ["16", "15", "16", "15", "10", "12", "14"]
        #expect(starts == (try days.map { try LanguageFixture.instant("2026-11-\($0)T00:00:00-08:00") }))
    }

    /// Q12: a month's name is the most recent such month that has begun (this November, last December); a month
    /// and a year by number; local midnight to local midnight across the daylight change of 1 November. Fails if
    /// `december` in November means next month, or months are cut in UTC.
    @Test func monthsAndYearsByNameAndNumber() throws {
        // Arrange
        let context = try LanguageFixture.context()
        let instant = LanguageFixture.instant

        // Act
        let november = Self.bounds("during:november", context)
        let nov = Self.bounds("during:Nov", context)
        let numbered = Self.bounds("during:2026-11", context)
        let december = Self.bounds("during:december", context)
        let year = Self.bounds("during:2026", context)

        // Assert
        let thisNovember = [try instant("2026-11-01T00:00:00-07:00"), try instant("2026-12-01T00:00:00-08:00")]
        #expect(november == thisNovember)
        #expect(nov == thisNovember)
        #expect(numbered == thisNovember)
        #expect(december == [try instant("2025-12-01T00:00:00-08:00"), try instant("2026-01-01T00:00:00-08:00")])
        #expect(year == [try instant("2026-01-01T00:00:00-08:00"), try instant("2027-01-01T00:00:00-08:00")])
    }

    /// Q12: a day is local midnight to local midnight, so the day daylight time starts lasts 23 hours. Fails if a
    /// day is taken as 24 hours from midnight.
    @Test func aDayRunsMidnightToMidnightAcrossADaylightChange() throws {
        // Arrange
        let context = try LanguageFixture.context()

        // Act
        let bounds = Self.bounds("on:2026-03-08", context)

        // Assert
        #expect(bounds == [
            try LanguageFixture.instant("2026-03-08T00:00:00-08:00"), try LanguageFixture.instant("2026-03-09T00:00:00-07:00"),
        ])
    }

    /// Q12: the time zone is the one passed in. The same day and the same "today" in UTC+14 and UTC-11 give
    /// different instants, so whatever this Mac's own zone is, at least one of them differs from it. Deliberate
    /// mistake it catches: the time zone taken from the system.
    @Test func timeZoneIsThePersonsNotTheSystems() throws {
        // Arrange
        let now = "2026-11-16T23:30:00Z"
        let kiritimati = try LanguageFixture.context(now: now, zone: "Pacific/Kiritimati")
        let pagoPago = try LanguageFixture.context(now: now, zone: "Pacific/Pago_Pago")

        // Act
        let day = [Self.bounds("on:2026-11-16", kiritimati).first ?? nil, Self.bounds("on:2026-11-16", pagoPago).first ?? nil]
        let today = [Self.bounds("on:today", kiritimati).first ?? nil, Self.bounds("on:today", pagoPago).first ?? nil]

        // Assert
        #expect(day == [try LanguageFixture.instant("2026-11-15T10:00:00Z"), try LanguageFixture.instant("2026-11-16T11:00:00Z")])
        #expect(today == [try LanguageFixture.instant("2026-11-16T10:00:00Z"), try LanguageFixture.instant("2026-11-16T11:00:00Z")])
    }

    /// Q12: month and weekday names of the person's language are read beside English, accents folded. Fails if
    /// `during:noviembre` is unreadable or `sabado` does not find `sábado`.
    @Test func namesInThePersonsLanguage() throws {
        // Arrange
        let context = try LanguageFixture.context(
            months: ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"],
            weekdays: ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"])

        // Act
        let values = ["during:noviembre", "on:sabado", "on:Miércoles", "during:november"].map { text in
            Clause.onlyFilter(of: SearchQueryParser.parse(text, dates: context))
        }

        // Assert
        let november = DateInterval(
            start: try LanguageFixture.instant("2026-11-01T00:00:00-07:00"), end: try LanguageFixture.instant("2026-12-01T00:00:00-08:00"))
        #expect(values == [
            .date(.during, SearchDate(value: .monthName(11), interval: november)),
            .date(.on, SearchDate(value: .weekday(7), interval: try Self.day("2026-11-14"))),
            .date(.on, SearchDate(value: .weekday(4), interval: try Self.day("2026-11-11"))),
            .date(.during, SearchDate(value: .monthName(11), interval: november)),
        ])
    }

    /// Q12: the forms each read as what was typed; a day that does not exist, a month 13, year 0, other
    /// separators and words are unreadable, with their diagnostic, and the filter stays (unresolved, S7). Fails
    /// if `before:someday` is dropped or `2026-02-30` rolls into March.
    @Test func formsAndUnreadableDates() throws {
        // Arrange
        let context = try LanguageFixture.context()
        let texts = [
            "on:2026-9-1", "on:2026-11", "on:2026", "before:someday", "on:2026-02-30", "on:2026-13", "during:0000",
            "on:2026/11/16", "on:26-11-16", "on:2026-011-16",
        ]

        // Act
        let queries = texts.map { SearchQueryParser.parse($0, dates: context) }

        // Assert
        let dates = queries.map { query -> SearchDate? in
            guard case .date(_, let date) = Clause.onlyFilter(of: query) else {
                return nil
            }
            return date
        }
        #expect(dates.map { $0?.value } == [
            .day(year: 2026, month: 9, day: 1), .month(year: 2026, month: 11), .year(2026), .unreadable("someday"),
            .day(year: 2026, month: 2, day: 30), .month(year: 2026, month: 13), .year(0), .unreadable("2026/11/16"),
            .unreadable("26-11-16"), .unreadable("2026-011-16"),
        ])
        #expect(dates.map { $0?.interval == nil } == [false, false, false, true, true, true, true, true, true, true])
        #expect(queries[3].diagnostics.map(\.kind) == [.unreadableValue(.before)])
        #expect(queries[3].requirements.count == 1)
    }

    /// One local day in Los Angeles.
    private static func day(_ text: String) throws -> DateInterval {
        let start = try LanguageFixture.instant(text + "T00:00:00-08:00")
        return DateInterval(start: start, duration: 86_400)
    }
}
