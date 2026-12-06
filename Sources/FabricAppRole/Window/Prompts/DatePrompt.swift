package import AppKit
internal import FabricStrings
package import FabricUI

extension SheetPrompts {
    /// Jump to Date…'s sheet: the question, a month calendar that starts on `latest` and offers no later day,
    /// then Cancel and Jump; without a window nothing is chosen, and dismissing the prompt takes the sheet down.
    @discardableResult
    package func chooseDate(latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let (sheet, picker) = Self.jumpToDateSheet(latest: latest, calendar: calendar)
        sheet.window.centeredSize = sheet.preferredContentSize
        return begin(sheet, on: window) { response in
            guard response == .alertFirstButtonReturn else {
                answer(.cancelled)
                return
            }
            answer(.chosen(picker.dateValue))
        }
    }

    /// Custom Range…'s sheet (C-197): the question and its line, then From and To side by side, each a month calendar
    /// offering no day after `latest`, starting on `initial`'s first and last day, and Cancel and Search. To never
    /// shows a day before From: moving From past it moves To with it. Without a window nothing is chosen, and
    /// dismissing the prompt takes the sheet down.
    @discardableResult
    package func chooseDateRange(
        initial: ClosedRange<Date>, latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateRangeAnswer) -> Void
    ) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let (sheet, chosen) = Self.customRangeSheet(initial: initial, latest: latest, calendar: calendar)
        sheet.window.centeredSize = sheet.preferredContentSize
        return begin(sheet, on: window) { response in
            guard response == .alertFirstButtonReturn else {
                answer(.cancelled)
                return
            }
            answer(.chosen(chosen()))
        }
    }

    /// Jump to Date…'s sheet as `chooseDate` shows it, loaded, and its calendar (C-169's renders draw this sheet).
    package static func jumpToDateSheet(latest: Date, calendar: Calendar) -> (sheet: PromptSheet, picker: MonthCalendarView) {
        let picker = Self.calendar(latest: latest, calendar: calendar, width: MonthCalendarView.naturalWidth)
        let sheet = PromptSheet(
            question: PromptQuestion(title: L10n.jumpToDateTitle(), detail: "", confirm: L10n.jumpToDateConfirm(), cancel: AppCopy.cancel, reach: .onlyHere),
            control: picker, width: MonthCalendarView.naturalWidth + 2 * FabricMetric[.sheetPadding])
        _ = sheet.view
        return (sheet, picker)
    }

    /// Custom Range…'s sheet as `chooseDateRange` shows it, loaded, and the days it has chosen (C-169's renders draw it).
    package static func customRangeSheet(initial: ClosedRange<Date>, latest: Date, calendar: Calendar)
        -> (sheet: PromptSheet, chosen: () -> ClosedRange<Date>)
    {
        let days = RangeCalendars(initial: initial, latest: latest, calendar: calendar, width: (Self.sheetColumn - SearchPageMetrics.rangeCalendarGap) / 2)
        // Each label sits on its calendar as a field's label on its field (N28L-32: the system calendar's own top
        // margin set From and To about 38 pt above their months).
        let calendars = FormKit.row(
            [FormKit.labelled(L10n.searchRangeFrom(), days.first), FormKit.labelled(L10n.searchRangeTo(), days.last)], spacing: SearchPageMetrics.rangeCalendarGap)
        calendars.alignment = .top
        let control = FormKit.column([days.summary, calendars], spacing: FabricMetric[.space12])
        FormKit.fillWidth(control)
        days.first.widthAnchor.constraint(equalTo: days.last.widthAnchor).isActive = true
        let sheet = PromptSheet(
            question: PromptQuestion(title: L10n.searchRangeTitle(), detail: L10n.searchRangeDetail(), confirm: L10n.searchRangeConfirm(), cancel: AppCopy.cancel, reach: .onlyHere),
            control: control, focus: days.first)
        _ = sheet.view
        return (sheet, { days.chosen })
    }

    /// The width a question sheet gives its body: the sheet's, less its padding at each side.
    static var sheetColumn: CGFloat { PromptSheet.width - 2 * FabricMetric[.sheetPadding] }

    /// The month calendar of the sheet in `calendar` (the transcript's, whose days its rows show), `width` wide, on
    /// `latest` and ending there (N28L-33: the system's fixed 139 pt picker left most of the sheet empty).
    static func calendar(latest: Date, calendar: Calendar, width: CGFloat) -> MonthCalendarView {
        let picker = MonthCalendarView(width: width, calendar: calendar)
        picker.maxDate = latest
        picker.dateValue = latest
        picker.setVoiceOverLabel(L10n.jumpToDateCalendar())
        picker.translatesAutoresizingMaskIntoConstraints = false
        return picker
    }
}

/// Custom Range…'s two calendars: the first day searched and the last, the last kept on or after the first.
@MainActor
final class RangeCalendars: NSObject {
    /// The first day searched.
    let first: MonthCalendarView
    /// The last day searched.
    let last: MonthCalendarView
    /// The current inclusive range is visible even while browsing another month.
    let summary = FormKit.label("", font: FormKit.bodyFont, ink: .bodyText, lines: 0)
    /// The calendar the days are counted in.
    private let calendar: Calendar

    /// Calendars `width` wide on `initial`'s first and last day, offering no day after `latest`.
    init(initial: ClosedRange<Date>, latest: Date, calendar: Calendar, width: CGFloat) {
        self.calendar = calendar
        first = SheetPrompts.calendar(latest: latest, calendar: calendar, width: width)
        last = SheetPrompts.calendar(latest: latest, calendar: calendar, width: width)
        super.init()
        first.dateValue = min(initial.lowerBound, latest)
        last.dateValue = min(max(initial.upperBound, first.dateValue), latest)
        last.minDate = first.dateValue
        first.setVoiceOverLabel(L10n.searchRangeFromCalendar())
        last.setVoiceOverLabel(L10n.searchRangeToCalendar())
        first.target = self
        first.action = #selector(firstChanged(_:))
        last.target = self
        last.action = #selector(lastChanged(_:))
        updateRange()
    }

    /// The days chosen, the first through the last.
    var chosen: ClosedRange<Date> {
        let start = calendar.startOfDay(for: first.dateValue)
        return start...max(calendar.startOfDay(for: last.dateValue), start)
    }

    /// From moved: To offers no earlier day and moves along when it showed one.
    @objc private func firstChanged(_ sender: MonthCalendarView) {
        last.minDate = first.dateValue
        if last.dateValue < first.dateValue {
            last.dateValue = first.dateValue
        }
        updateRange()
    }

    @objc private func lastChanged(_ sender: MonthCalendarView) {
        updateRange()
    }

    private func updateRange() {
        let range = chosen
        first.highlightedRange = range
        last.highlightedRange = range
        let style = Date.FormatStyle(date: .abbreviated, locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
        let from = range.lowerBound.formatted(style)
        let through = range.upperBound.formatted(style)
        summary.stringValue = from == through ? from : from + " – " + through
    }
}
