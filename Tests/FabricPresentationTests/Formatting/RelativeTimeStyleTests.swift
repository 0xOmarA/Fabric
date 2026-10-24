import FabricCore
import FabricPresentation
import Foundation
import Testing

/// Messages' relative times (DESIGN.md C4, C7, D18) under a fixed clock and time zone: Wednesday 30 September 2026,
/// 14:00 in New York.
@Suite
struct RelativeTimeStyleTests {
    /// Date lines in en_US read "Today 8:42 AM", "Yesterday 10:12 AM", "Saturday 1:38 AM" (four days back) and
    /// "Thursday 9:05 AM" (six days back, the last day a weekday name stands in), "Wed, Sep 23 at 4:20 PM" seven days
    /// back and "Fri, Aug 28 at 11:30 AM" within the year, and "Aug 14, 2025 at 9:41 AM" before it; each locale gives
    /// its own day words, order and digits.
    @Test func timeLinesFollowTheRules() throws {
        // Arrange
        let clock = try FixedClock()
        let moments = try clock.moments()

        // Act
        let lines = Dictionary(uniqueKeysWithValues: FixedClock.locales.map { identifier in
            (identifier, moments.map { RelativeTimeStyle(formatter: clock.formatter(identifier)).timeLine(of: $0, now: clock.now) })
        })

        // Assert
        #expect(lines["en_US"] == [
            "Today 8:42\u{202F}AM", "Yesterday 10:12\u{202F}AM", "Saturday 1:38\u{202F}AM", "Thursday 9:05\u{202F}AM", "Wed, Sep 23 at 4:20\u{202F}PM",
            "Fri, Aug 28 at 11:30\u{202F}AM", "Aug 14, 2025 at 9:41\u{202F}AM",
        ])
        #expect(lines["de_DE"] == FixedClock.expectedTimeLines["de_DE"])
        #expect(lines["ja_JP"] == FixedClock.expectedTimeLines["ja_JP"])
        #expect(lines["ar_EG"] == FixedClock.expectedTimeLines["ar_EG"])
    }

    /// Conversation rows in en_US read the time today, "Yesterday", the weekday within the last six days, then the
    /// short numeric date ("9/23/26", "8/14/25"); each locale gives its own forms.
    @Test func relativeTimesFollowMessagesRules() throws {
        // Arrange
        let clock = try FixedClock()
        let moments = try clock.moments()

        // Act
        let rows = Dictionary(uniqueKeysWithValues: FixedClock.locales.map { identifier in
            (identifier, moments.map { RelativeTimeStyle(formatter: clock.formatter(identifier)).listTime(of: $0, now: clock.now) })
        })
        let days = moments.map { RelativeTimeStyle(formatter: clock.formatter("en_US")).day(of: TimeFormatter.date(of: $0), now: clock.now) }

        // Assert
        #expect(rows["en_US"] == ["8:42\u{202F}AM", "Yesterday", "Saturday", "Thursday", "9/23/26", "8/28/26", "8/14/25"])
        #expect(rows["de_DE"] == FixedClock.expectedListTimes["de_DE"])
        #expect(rows["ja_JP"] == FixedClock.expectedListTimes["ja_JP"])
        #expect(rows["ar_EG"] == FixedClock.expectedListTimes["ar_EG"])
        #expect(days == [.today, .yesterday, .thisWeek, .thisWeek, .thisYear, .thisYear, .earlier])
    }
}

/// The fixed clock, time zone and moments of the relative-time tests.
struct FixedClock {
    /// The locales the tests format in.
    static let locales = ["en_US", "de_DE", "ja_JP", "ar_EG"]

    /// The calendar in New York.
    let calendar: Calendar
    /// Now: Wednesday 30 September 2026, 14:00 in New York.
    let now: Date

    /// The clock.
    init() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        self.calendar = calendar
        now = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 14)))
    }

    /// A formatter in `identifier`'s locale over the clock's calendar.
    func formatter(_ identifier: String) -> TimeFormatter {
        var localized = calendar
        localized.locale = Locale(identifier: identifier)
        return TimeFormatter(calendar: localized, locale: Locale(identifier: identifier))
    }

    /// Today 8:42, yesterday 10:12, Saturday 1:38, six days back 9:05, seven days back 16:20, 28 August 11:30 and
    /// 14 August 2025 9:41, as server instants.
    func moments() throws -> [ServerInstant] {
        let parts: [[Int]] = [[2026, 9, 30, 8, 42], [2026, 9, 29, 10, 12], [2026, 9, 26, 1, 38], [2026, 9, 24, 9, 5], [2026, 9, 23, 16, 20], [2026, 8, 28, 11, 30], [2025, 8, 14, 9, 41]]
        return try parts.map { part in
            let date = try #require(calendar.date(from: DateComponents(year: part[0], month: part[1], day: part[2], hour: part[3], minute: part[4])))
            return ServerInstant(milliseconds: Int64(date.timeIntervalSince1970 * 1_000))
        }
    }

    /// The date lines other locales give, read from the system's formatters and checked by eye against each locale's
    /// conventions (relative day word, 24-hour clocks, Arabic-Indic digits).
    static let expectedTimeLines: [String: [String]] = [
        "de_DE": ["Heute 8:42", "Gestern 10:12", "Samstag 1:38", "Donnerstag 9:05", "Mi. 23. Sept., 16:20", "Fr. 28. Aug., 11:30", "14. Aug. 2025, 09:41"],
        "ja_JP": ["今日 8:42", "昨日 10:12", "土曜日 1:38", "木曜日 9:05", "9月23日(水) 16:20", "8月28日(金) 11:30", "2025年8月14日 9:41"],
        "ar_EG": [
            "اليوم ٨:٤٢\u{A0}ص", "أمس ١٠:١٢\u{A0}ص", "السبت ١:٣٨\u{A0}ص", "الخميس ٩:٠٥\u{A0}ص", "أربعاء، ٢٣ سبتمبر، ٤:٢٠\u{A0}م",
            "جمعة، ٢٨ أغسطس، ١١:٣٠\u{A0}ص", "١٤ أغسطس، ٢٠٢٥، ٩:٤١\u{A0}ص",
        ],
    ]

    /// The row times other locales give.
    static let expectedListTimes: [String: [String]] = [
        "de_DE": ["8:42", "Gestern", "Samstag", "Donnerstag", "23.9.26", "28.8.26", "14.8.25"],
        "ja_JP": ["8:42", "昨日", "土曜日", "木曜日", "26/9/23", "26/8/28", "25/8/14"],
        "ar_EG": ["٨:٤٢\u{A0}ص", "أمس", "السبت", "الخميس", "٢٣\u{200F}/٩\u{200F}/٢٦", "٢٨\u{200F}/٨\u{200F}/٢٦", "١٤\u{200F}/٨\u{200F}/٢٥"],
    ]
}
