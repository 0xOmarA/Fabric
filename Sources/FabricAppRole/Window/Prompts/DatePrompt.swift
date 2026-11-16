package import AppKit
internal import FabricStrings
internal import FabricUI

extension SheetPrompts {
    /// Jump to Date…'s sheet: the question and its line, a month calendar that starts on `latest` and offers no later day,
    /// then Cancel and Jump; without a window nothing is chosen, and dismissing the prompt takes the sheet down.
    @discardableResult
    package func chooseDate(latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let picker = Self.calendar(latest: latest, calendar: calendar)
        let sheet = PromptSheet(
            question: PromptQuestion(title: L10n.jumpToDateTitle(), detail: L10n.jumpToDateDetail(), confirm: L10n.jumpToDateConfirm(), cancel: AppCopy.cancel, reach: .onlyHere),
            control: picker)
        _ = sheet.view
        return begin(sheet, on: window) { response in
            guard response == .alertFirstButtonReturn else {
                answer(.cancelled)
                return
            }
            answer(.chosen(picker.dateValue))
        }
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
