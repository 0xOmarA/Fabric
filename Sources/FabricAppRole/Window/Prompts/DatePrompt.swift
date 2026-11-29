package import AppKit
internal import FabricStrings
package import FabricUI

extension SheetPrompts {
    /// Jump to Date…'s sheet: the question and its line, a month calendar that starts on `latest` and offers no later day,
    /// then Cancel and Jump; without a window nothing is chosen, and dismissing the prompt takes the sheet down.
    @discardableResult
    package func chooseDate(latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let (sheet, picker) = Self.jumpToDateSheet(latest: latest, calendar: calendar)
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
        return begin(sheet, on: window) { response in
            guard response == .alertFirstButtonReturn else {
                answer(.cancelled)
                return
            }
            answer(.chosen(chosen()))
        }
    }

    /// Jump to Date…'s sheet as `chooseDate` shows it, loaded, and its calendar (C-169's renders draw this sheet).
    package static func jumpToDateSheet(latest: Date, calendar: Calendar) -> (sheet: PromptSheet, picker: NSDatePicker) {
        let picker = Self.calendar(latest: latest, calendar: calendar)
        let sheet = PromptSheet(
            question: PromptQuestion(title: L10n.jumpToDateTitle(), detail: L10n.jumpToDateDetail(), confirm: L10n.jumpToDateConfirm(), cancel: AppCopy.cancel, reach: .onlyHere),
            control: picker)
        _ = sheet.view
        return (sheet, picker)
    }

    /// Custom Range…'s sheet as `chooseDateRange` shows it, loaded, and the days it has chosen (C-169's renders draw it).
    package static func customRangeSheet(initial: ClosedRange<Date>, latest: Date, calendar: Calendar)
        -> (sheet: PromptSheet, chosen: () -> ClosedRange<Date>)
    {
        let days = RangeCalendars(initial: initial, latest: latest, calendar: calendar)
        let control = FormKit.row(
            [FormKit.labelled(L10n.searchRangeFrom(), days.first), FormKit.labelled(L10n.searchRangeTo(), days.last)], spacing: SearchPageMetrics.rangeCalendarGap)
        control.alignment = .top
        let sheet = PromptSheet(
            question: PromptQuestion(title: L10n.searchRangeTitle(), detail: L10n.searchRangeDetail(), confirm: L10n.searchRangeConfirm(), cancel: AppCopy.cancel, reach: .onlyHere),
            control: control, focus: days.first)
        _ = sheet.view
        return (sheet, { days.chosen })
    }

    /// The month calendar of the sheet in `calendar` (the transcript's, whose days its rows show), days only, on `latest`
    /// and ending there.
    static func calendar(latest: Date, calendar: Calendar) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.calendar = calendar
        picker.timeZone = calendar.timeZone
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.datePickerMode = .single
        picker.isBezeled = false
        picker.drawsBackground = false
        picker.font = FormKit.bodyFont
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
    let first: NSDatePicker
    /// The last day searched.
    let last: NSDatePicker
    /// The calendar the days are counted in.
    private let calendar: Calendar

    /// Calendars on `initial`'s first and last day, offering no day after `latest`.
    init(initial: ClosedRange<Date>, latest: Date, calendar: Calendar) {
        self.calendar = calendar
        first = SheetPrompts.calendar(latest: latest, calendar: calendar)
        last = SheetPrompts.calendar(latest: latest, calendar: calendar)
        super.init()
        first.dateValue = min(initial.lowerBound, latest)
        last.dateValue = min(max(initial.upperBound, first.dateValue), latest)
        last.minDate = first.dateValue
        first.setVoiceOverLabel(L10n.searchRangeFromCalendar())
        last.setVoiceOverLabel(L10n.searchRangeToCalendar())
        first.target = self
        first.action = #selector(firstChanged(_:))
    }

    /// The days chosen, the first through the last.
    var chosen: ClosedRange<Date> {
        let start = calendar.startOfDay(for: first.dateValue)
        return start...max(calendar.startOfDay(for: last.dateValue), start)
    }

    /// From moved: To offers no earlier day and moves along when it showed one.
    @objc private func firstChanged(_ sender: NSDatePicker) {
        last.minDate = first.dateValue
        if last.dateValue < first.dateValue {
            last.dateValue = first.dateValue
        }
    }
}
