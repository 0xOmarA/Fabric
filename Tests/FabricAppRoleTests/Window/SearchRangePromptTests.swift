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

    /// Mistake: a label floating above its calendar (N28L-32: From and To stood about 38 pt above their months) or a
    /// Jump to Date calendar left small at the sheet's leading edge (N28L-33: 139 pt of a 480 pt sheet). Each range label
    /// stands over its month as a field's label over its field (`FormKit.labelGap`), Jump to Date's month takes Slack's
    /// day cells in a sheet sized to it, and the two range calendars share the column.
    @Test func theCalendarsFillTheSheetAndSitUnderTheirLabels() throws {
        // Arrange
        let (window, _) = SlackPromptTests.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let calendar = Self.calendar
        let day = { (day: Int) in calendar.date(from: DateComponents(year: 2026, month: 11, day: day)) ?? .distantPast }
        let column = PromptSheet.width - 2 * FabricMetric[.sheetPadding]

        // Act
        prompts.chooseDateRange(initial: day(3)...day(9), latest: day(16), calendar: calendar, on: window) { _ in }
        let range = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        range.view.layoutSubtreeIfNeeded()
        let control = try #require(range.control)
        let calendars = Self.pickers(in: control)
        let labels = Self.textFields(in: control).filter { ["From", "To"].contains($0.stringValue) }.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        let ordered = calendars.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        let gaps = zip(labels, ordered).map { label, month in label.convert(label.bounds, to: nil).minY - month.convert(month.bounds, to: nil).maxY }
        range.cancelButton?.performClick(nil)
        prompts.chooseDate(latest: day(16), calendar: calendar, on: window) { _ in }
        let jump = try #require(sheets.attachedSheet?.contentViewController as? PromptSheet)
        jump.view.layoutSubtreeIfNeeded()
        let jumpControl = try #require(jump.control)
        let month = try #require(jumpControl as? MonthCalendarView ?? Self.pickers(in: jumpControl).first)
        jump.cancelButton?.performClick(nil)
        window.close()

        // Assert
        #expect(calendars.count == 2)
        #expect(gaps.count == 2 && gaps.allSatisfy { $0 >= 0 && $0 <= FormKit.labelGap + 1 }, "label to month title: \(gaps)")
        #expect(abs(month.frame.width - MonthCalendarView.naturalWidth) < 0.5, "Jump to Date's month is \(month.frame.width) pt")
        #expect(abs(calendars.map(\.frame.width).reduce(0, +) + SearchPageMetrics.rangeCalendarGap - column) < 1, "\(calendars.map(\.frame.width))")
    }

    /// The month calendars under `view`, in order.
    static func pickers(in view: NSView) -> [MonthCalendarView] {
        view.subviews.flatMap { subview in [subview as? MonthCalendarView].compactMap(\.self) + pickers(in: subview) }
    }

    /// The labels under `view`.
    static func textFields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { subview in [subview as? NSTextField].compactMap(\.self) + textFields(in: subview) }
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
