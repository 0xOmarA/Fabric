import AppKit
import FabricAppRole
import FabricUI
import Foundation
import Testing

/// Custom Range…'s sheet (C-197): the results page's More › Date asks for the first and the last day to search with two
/// month calendars, From and To. Each test names the mistake it fails on.
@MainActor
@Suite
struct SearchRangePromptTests {
    /// Mistake: the sheet starting elsewhere than the days given, offering days after today, a To calendar left on a
    /// day before From once From moves past it, calendars VoiceOver cannot tell apart, or Search answering other days
    /// than the two shown (or Cancel answering any).
    @Test func fromAndToAskTheDaysAndSearchAnswersThem() throws {
        // Arrange
        let (window, _) = SlackPromptTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let calendar = Self.calendar
        let day = { (day: Int) in calendar.date(from: DateComponents(year: 2026, month: 11, day: day)) ?? .distantPast }
        var answers: [DateRangeAnswer] = []

        // Act
        prompts.chooseDateRange(initial: day(3)...day(9), latest: day(16), calendar: calendar, on: window) { answers.append($0) }
        let sheet = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        _ = sheet.view
        let pickers = Self.pickers(in: try #require(sheet.control))
        let captions = Self.labels(in: try #require(sheet.control))
        let started = pickers.map(\.dateValue)
        let limits = pickers.map(\.maxDate)
        let spoken = pickers.map { $0.accessibilityLabel() ?? "" }
        pickers[0].dateValue = day(12)
        _ = pickers[0].sendAction(pickers[0].action, to: pickers[0].target)
        let moved = (pickers[1].dateValue, pickers[1].minDate)
        pickers[1].dateValue = day(14)
        sheet.confirmButton?.performClick(nil)
        prompts.chooseDateRange(initial: day(3)...day(9), latest: day(16), calendar: calendar, on: window) { answers.append($0) }
        let second = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        second.cancelButton?.performClick(nil)
        window.close()

        // Assert
        #expect(pickers.count == 2)
        #expect(captions.contains("From") && captions.contains("To"))
        #expect(started == [day(3), day(9)])
        #expect(limits == [day(16), day(16)])
        #expect(spoken == ["First day searched", "Last day searched"])
        #expect(moved.0 == day(12) && moved.1 == day(12))
        #expect(answers == [.chosen(day(12)...day(14)), .cancelled])
    }

    /// The date pickers under `view`, in order.
    static func pickers(in view: NSView) -> [NSDatePicker] {
        view.subviews.flatMap { subview in [subview as? NSDatePicker].compactMap(\.self) + pickers(in: subview) }
    }

    /// The words of the labels under `view`.
    static func labels(in view: NSView) -> [String] {
        view.subviews.flatMap { subview in [(subview as? NSTextField)?.stringValue].compactMap(\.self) + labels(in: subview) }
    }

    /// UTC.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }
}
