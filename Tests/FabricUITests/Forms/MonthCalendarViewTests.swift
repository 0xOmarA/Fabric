import AppKit
@testable import FabricUI
import Foundation
import Testing

/// The month calendar of Jump to Date and Custom Range (N28L-33).
@MainActor
@Suite
struct MonthCalendarViewTests {
    /// November 2026 in UTC, latest day the 16th: the month's 30 days show and no others, the 17th onward refuse, the
    /// chosen day is the one VoiceOver hears as chosen, each day is read by its whole date, → moves the chosen day by a
    /// day and ↑ by a week, a press on an offered day chooses it and tells the target, and none moves past the latest day.
    @Test func aMonthOffersItsDaysUpToTheLatest() throws {
        // Arrange
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_US")
        let day = { (day: Int) in calendar.date(from: DateComponents(year: 2026, month: 11, day: day)) ?? .distantPast }
        let month = MonthCalendarView(width: 432, calendar: calendar)
        month.maxDate = day(16)
        month.dateValue = day(10)
        month.frame = CGRect(origin: .zero, size: month.intrinsicContentSize)
        let target = Presses()
        month.target = target
        month.action = #selector(Presses.changed(_:))

        // Act
        month.layoutSubtreeIfNeeded()
        let shown = month.days.compactMap(\.face)
        let offered = shown.filter(\.offered).map(\.number)
        let chosen = shown.filter(\.chosen).map(\.number)
        let spoken = month.days.first { $0.face?.number == 10 }?.accessibilityLabel()
        month.keyDown(with: try Self.key(.rightArrow))
        let afterRight = calendar.component(.day, from: month.dateValue)
        month.keyDown(with: try Self.key(.upArrow))
        let afterUp = calendar.component(.day, from: month.dateValue)
        month.days.first { $0.face?.number == 16 }?.performClick(nil)
        let pressed = calendar.component(.day, from: month.dateValue)
        month.keyDown(with: try Self.key(.rightArrow))
        let pastLatest = calendar.component(.day, from: month.dateValue)

        // Assert
        #expect(shown.map(\.number) == Array(1...30))
        #expect(offered == Array(1...16))
        #expect(chosen == [10])
        #expect(spoken == "Tuesday, November 10, 2026", "\(String(describing: spoken))")
        #expect(afterRight == 11 && afterUp == 4)
        #expect(pressed == 16 && target.count == 3)
        #expect(pastLatest == 16)
        #expect(month.days.allSatisfy { $0.frame.width >= 30 }, "\(month.days.map(\.frame.width))")
    }

    /// A key event for `key` in no window.
    static func key(_ key: NSEvent.SpecialKey) throws -> NSEvent {
        let characters = String(Character(try #require(Unicode.Scalar(key.rawValue))))
        return try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
    }
}

/// Counts the calendar's actions.
@MainActor
private final class Presses: NSObject {
    /// Actions heard.
    var count = 0

    /// The calendar changed.
    @objc func changed(_ sender: Any?) {
        count += 1
    }
}
