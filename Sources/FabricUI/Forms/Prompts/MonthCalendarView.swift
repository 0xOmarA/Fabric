package import AppKit
internal import FabricComponents
internal import FabricStrings

/// A month calendar as wide as the sheet gives it (N28L-33: the system's clock-and-calendar picker is a fixed 139 × 148
/// pt, left in a 480 pt sheet with 11 pt days; Slack's date choice fills its dialog with a larger month): the month and
/// year at the leading edge with previous and next month at the trailing edge, the week's day names, then six weeks of
/// days, each a button VoiceOver reads by its whole date. The chosen day is filled in the selection blue, today is bold,
/// a day outside `minDate`...`maxDate` is dimmed and refuses, and the days of the neighbouring months are not drawn.
/// ← → ↑ ↓ move the chosen day by a day or a week, as the system picker does; moving past the month shows the next.
///
/// ```swift
/// let month = MonthCalendarView(width: 432, calendar: calendar)
/// month.maxDate = today
/// month.dateValue = today
/// ```
@MainActor
package final class MonthCalendarView: NSControl {
    /// The calendar the days are counted in.
    package let calendar: Calendar
    /// The width the view takes.
    private let width: CGFloat
    /// The chosen day.
    package var dateValue: Date {
        didSet {
            dateValue = clamped(dateValue)
            shownMonth = monthStart(of: dateValue)
            refresh()
        }
    }
    /// The inclusive search interval. A jump picker leaves this unset.
    package var highlightedRange: ClosedRange<Date>? {
        didSet { refresh() }
    }
    /// The earliest day offered; none without a limit.
    package var minDate: Date? {
        didSet { refresh() }
    }
    /// The latest day offered; none without a limit.
    package var maxDate: Date? {
        didSet { refresh() }
    }
    /// The first day of the month shown.
    private var shownMonth: Date
    /// The month and year.
    private let title: NSTextField
    /// Previous month.
    private let previous: ContentButton
    /// Next month.
    private let next: ContentButton
    /// The week's day names.
    private let weekdays: [NSTextField]
    /// Six weeks of day buttons, in reading order.
    package private(set) var days: [MonthDayButton] = []
    /// What a day's button shows: its date, or none for a day outside the month.
    private var cellDates: [Date?] = Array(repeating: nil, count: Metrics.cells)

    /// A calendar `width` wide counting days in `calendar`, on today.
    package init(width: CGFloat, calendar: Calendar) {
        self.width = width
        self.calendar = calendar
        let today = Date()
        dateValue = today
        var start = calendar.dateComponents([.year, .month], from: today)
        start.day = 1
        shownMonth = calendar.date(from: start) ?? today
        title = FormKit.label("", font: FabricFont.font(.prefsSectionTitle), ink: .bodyText)
        previous = ContentButton(symbol: SymbolUse(.chevronLeft, Metrics.arrowSize, .semibold), label: L10n.dateCalendarPreviousMonth())
        next = ContentButton(symbol: SymbolUse(.chevronRight, Metrics.arrowSize, .semibold), label: L10n.dateCalendarNextMonth())
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        weekdays = (0..<Metrics.columns).map { column in
            let label = FormKit.label(symbols[(column + calendar.firstWeekday - 1) % symbols.count], font: FormKit.metaFont, ink: .metaText)
            label.alignment = .center
            label.hideFromVoiceOver()
            return label
        }
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: width, height: Metrics.height)))
        for view in [title, previous, next] as [NSView] + weekdays {
            addSubview(view)
        }
        previous.target = self
        previous.action = #selector(previousMonth(_:))
        next.target = self
        next.action = #selector(nextMonth(_:))
        days = (0..<Metrics.cells).map { index in
            let day = MonthDayButton()
            day.tag = index
            day.target = self
            day.action = #selector(dayPressed(_:))
            addSubview(day)
            return day
        }
        setVoiceOverElement(true)
        setVoiceOverRole(.group)
        refresh()
    }

    /// Built in code only.
    package required init?(coder: NSCoder) { nil }

    /// The view draws from its top.
    override package var isFlipped: Bool { true }

    /// Its width and six weeks' height.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: width, height: Metrics.height)
    }

    /// Keeps the month controls and the visible days reachable inside the labelled group.
    override package func accessibilityChildren() -> [Any]? {
        [title, previous, next] as [NSView] + days.filter { !$0.isHidden }
    }

    /// The month's title row, the day names, then the weeks.
    override package func layout() {
        super.layout()
        let arrow = Metrics.arrowTarget
        next.frame = CGRect(x: bounds.width - arrow, y: 0, width: arrow, height: arrow)
        previous.frame = CGRect(x: bounds.width - 2 * arrow, y: 0, width: arrow, height: arrow)
        // The title stands at the top, so a label over the calendar is as far from it as a field's label from its field.
        title.frame = CGRect(x: 0, y: 0, width: previous.frame.minX, height: title.intrinsicContentSize.height)
        let cell = bounds.width / CGFloat(Metrics.columns)
        for (column, label) in weekdays.enumerated() {
            label.frame = CGRect(x: CGFloat(column) * cell, y: arrow, width: cell, height: Metrics.weekdayHeight)
        }
        let top = arrow + Metrics.weekdayHeight
        let rowHeight = min(Metrics.dayHeight, max(0, (bounds.height - top) / CGFloat(Metrics.cells / Metrics.columns)))
        let side = min(cell, rowHeight)
        for (index, day) in days.enumerated() {
            let column = index % Metrics.columns
            let row = index / Metrics.columns
            let x = CGFloat(column) * cell + (cell - side) / 2
            day.frame = CGRect(x: x, y: top + CGFloat(row) * rowHeight + (rowHeight - side) / 2, width: side, height: side)
        }
    }

    /// The chosen day moves by a day with ← →, by a week with ↑ ↓.
    override package func keyDown(with event: NSEvent) {
        let step: DateComponents? =
            switch event.specialKey {
            case .leftArrow?: DateComponents(day: -1)
            case .rightArrow?: DateComponents(day: 1)
            case .downArrow?: DateComponents(day: 7)
            case .upArrow?: DateComponents(day: -7)
            default: nil
            }
        guard let step else {
            super.keyDown(with: event)
            return
        }
        // At the first or last day offered the arrow is kept, as the system picker keeps it, with no beep.
        if let moved = calendar.date(byAdding: step, to: dateValue), offers(moved) {
            choose(moved)
        }
    }

    /// The keyboard reaches the calendar.
    override package var acceptsFirstResponder: Bool { true }

    /// The month's title's frame in `view`'s coordinates (nil: the window's), where a label over the calendar is measured
    /// from (tests read it back).
    package func titleFrame(in view: NSView?) -> CGRect {
        title.convert(title.bounds, to: view)
    }

    /// Whether `date` lies within the offered days.
    package func offers(_ date: Date) -> Bool {
        let day = calendar.startOfDay(for: date)
        if let minDate, day < calendar.startOfDay(for: minDate) { return false }
        if let maxDate, day > calendar.startOfDay(for: maxDate) { return false }
        return true
    }

    /// The month's title, the arrows' states and every day's face for the month shown.
    private func refresh() {
        title.stringValue = shownMonth.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.wide).year())
        let previousEnd = calendar.date(byAdding: .day, value: -1, to: shownMonth) ?? shownMonth
        previous.isEnabled = offers(previousEnd) || minDate == nil
        let nextStart = calendar.date(byAdding: .month, value: 1, to: shownMonth) ?? shownMonth
        next.isEnabled = maxDate.map { calendar.startOfDay(for: nextStart) <= calendar.startOfDay(for: $0) } ?? true
        let lead = (calendar.component(.weekday, from: shownMonth) - calendar.firstWeekday + Metrics.columns) % Metrics.columns
        let count = calendar.range(of: .day, in: .month, for: shownMonth)?.count ?? 0
        let today = calendar.startOfDay(for: Date())
        let chosen = calendar.startOfDay(for: dateValue)
        for (index, day) in days.enumerated() {
            let number = index - lead + 1
            guard number >= 1, number <= count, let date = calendar.date(byAdding: .day, value: number - 1, to: shownMonth) else {
                cellDates[index] = nil
                day.show(nil)
                continue
            }
            cellDates[index] = date
            day.show(
                MonthDayButton.Face(
                    number: number, spoken: date.formatted(Date.FormatStyle(date: .complete, locale: locale, calendar: calendar, timeZone: calendar.timeZone)),
                    chosen: calendar.startOfDay(for: date) == chosen, today: calendar.startOfDay(for: date) == today,
                    offered: offers(date), inRange: highlightedRange?.contains(calendar.startOfDay(for: date)) == true))
        }
        needsLayout = true
    }

    /// The locale the month and its days are written in: the calendar's, else the person's; a calendar made by its
    /// identifier carries the root locale, which writes November as "M11".
    private var locale: Locale {
        guard let own = calendar.locale, !own.identifier.isEmpty else {
            return .autoupdatingCurrent
        }
        return own
    }

    /// `date` within the offered days.
    private func clamped(_ date: Date) -> Date {
        if let minDate, date < minDate { return minDate }
        if let maxDate, date > maxDate { return maxDate }
        return date
    }

    /// The first day of `date`'s month.
    private func monthStart(of date: Date) -> Date {
        var parts = calendar.dateComponents([.year, .month], from: date)
        parts.day = 1
        return calendar.date(from: parts) ?? date
    }

    /// Chooses `date` and tells the target, as the system picker does on a change.
    private func choose(_ date: Date) {
        dateValue = date
        sendAction(action, to: target)
    }

    /// A day was pressed.
    @objc private func dayPressed(_ sender: NSButton) {
        guard cellDates.indices.contains(sender.tag), let date = cellDates[sender.tag], offers(date) else { return }
        choose(date)
    }

    /// Shows the month before.
    @objc private func previousMonth(_ sender: Any?) {
        shownMonth = calendar.date(byAdding: .month, value: -1, to: shownMonth) ?? shownMonth
        refresh()
    }

    /// Shows the month after.
    @objc private func nextMonth(_ sender: Any?) {
        shownMonth = calendar.date(byAdding: .month, value: 1, to: shownMonth) ?? shownMonth
        refresh()
    }

    /// The calendar's measures.
    private enum Metrics {
        /// Days in a week.
        static let columns = 7
        /// Six weeks of days.
        static let cells = 42
        /// The arrows' glyph size: the day names' type size.
        static var arrowSize: CGFloat { FormKit.metaFont.pointSize }
        /// The arrows' square target, also the title row's height.
        static let arrowTarget: CGFloat = 28
        /// The day names' row.
        static var weekdayHeight: CGFloat { FabricMetric[.space24] }
        /// A week's row.
        static var dayHeight: CGFloat { FabricMetric[.space32] }
        /// The whole calendar's height.
        static var height: CGFloat { arrowTarget + weekdayHeight + dayHeight * CGFloat(cells / columns) }
    }
}

/// One day of `MonthCalendarView`: its number, filled while chosen, bold today, dimmed and refusing outside the offered
/// days, hidden outside the month; VoiceOver reads its whole date.
@MainActor
package final class MonthDayButton: NSButton {
    /// What the day shows.
    package struct Face: Equatable {
        /// The day of the month.
        let number: Int
        /// The whole date, as VoiceOver reads it.
        let spoken: String
        /// Whether it is the chosen day.
        let chosen: Bool
        /// Whether it is today.
        let today: Bool
        /// Whether it may be chosen.
        let offered: Bool
        let inRange: Bool
    }

    /// What the day shows now; none outside the month.
    package private(set) var face: Face?

    /// An empty day.
    init() {
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        setButtonType(.momentaryChange)
        focusRingType = .none
    }

    /// Built in code only.
    required init?(coder: NSCoder) { nil }

    /// Shows `face`, or nothing for a day outside the month.
    func show(_ face: Face?) {
        self.face = face
        isHidden = face == nil
        guard let face else {
            return
        }
        let ink: ColourRole = face.chosen ? .onPrimary : face.offered ? .bodyText : .metaText
        let font = FabricFont.font(size: FormKit.bodyFont.pointSize, weight: face.today || face.chosen ? .bold : .regular, design: .standard)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: "\(face.number)", attributes: [.font: font, .foregroundColor: FabricColor.color(ink).withAlphaComponent(face.offered ? 1 : 0.5), .paragraphStyle: paragraph])
        isEnabled = face.offered
        setVoiceOverLabel(face.spoken)
        setVoiceOverValue(face.chosen ? L10n.dateCalendarChosen() : face.inRange ? "In the selected date range" : nil)
        needsLayout = true
        needsDisplay = true
    }

    /// The chosen day's round fill.
    override package func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        layer?.backgroundColor = if face?.chosen == true {
            FabricColor.color(.prefsNavSelected).cgColor
        } else if face?.inRange == true {
            FabricColor.color(.selectedCardTint).cgColor
        } else {
            nil
        }
    }
}
