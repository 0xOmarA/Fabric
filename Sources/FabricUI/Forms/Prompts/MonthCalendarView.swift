package import AppKit
internal import FabricComponents
internal import FabricStrings
internal import FabricTextLayout

/// A month calendar as wide as the sheet gives it (N28L-33: the system's clock-and-calendar picker is a fixed 139 × 148
/// pt, left in a 480 pt sheet with 11 pt days): Slack's month, its title centred between previous year and month and
/// next month and year, the week's two-letter day names, then six weeks of days in a ruled grid, each a button VoiceOver
/// reads by its whole date. The chosen day's cell is tinted and outlined in the focus blue with a ring round its number,
/// today is bold, a day outside `minDate`...`maxDate` is dimmed and refuses, and the neighbouring months' days are not drawn.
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
    /// The same month a year before.
    private let previousYear: ContentButton
    /// The same month a year after.
    private let nextYear: ContentButton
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
        title.alignment = .center
        previous = ContentButton(symbol: SymbolUse(.chevronLeft, Metrics.arrowSize), label: L10n.dateCalendarPreviousMonth())
        next = ContentButton(symbol: SymbolUse(.chevronRight, Metrics.arrowSize), label: L10n.dateCalendarNextMonth())
        previousYear = ContentButton(symbol: SymbolUse(.chevronLeft2, Metrics.arrowSize), label: L10n.dateCalendarPreviousYear())
        nextYear = ContentButton(symbol: SymbolUse(.chevronRight2, Metrics.arrowSize), label: L10n.dateCalendarNextYear())
        let symbols = calendar.shortStandaloneWeekdaySymbols.map { String($0.prefix(2)) }
        let weekdayFont = FabricFont.font(size: FormKit.bodyFont.pointSize, weight: .bold, design: .standard)
        weekdays = (0..<Metrics.columns).map { column in
            let label = FormKit.label(symbols[(column + calendar.firstWeekday - 1) % symbols.count], font: weekdayFont, ink: .bodyText)
            label.alignment = .center
            label.hideFromVoiceOver()
            return label
        }
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: width, height: Metrics.height(width: width))))
        for view in [title, previousYear, previous, next, nextYear] as [NSView] + weekdays {
            addSubview(view)
        }
        previous.target = self
        previous.action = #selector(previousMonth(_:))
        next.target = self
        next.action = #selector(nextMonth(_:))
        previousYear.target = self
        previousYear.action = #selector(previousYearPressed(_:))
        nextYear.target = self
        nextYear.action = #selector(nextYearPressed(_:))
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

    /// The width that gives Slack's day cells.
    package static var naturalWidth: CGFloat { Metrics.width(cell: Metrics.cellWidth) }

    /// The view draws from its top.
    override package var isFlipped: Bool { true }

    /// Its width and six weeks' height.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: width, height: Metrics.height(width: width))
    }

    /// Keeps the month controls and the visible days reachable inside the labelled group.
    override package func accessibilityChildren() -> [Any]? {
        [title, previousYear, previous, next, nextYear] as [NSView] + days.filter { !$0.isHidden }
    }

    /// The month's title row, the day names, then the weeks.
    override package func layout() {
        super.layout()
        let grid = gridFrame
        let arrow = Metrics.arrowTarget
        previousYear.frame = CGRect(x: grid.minX, y: 0, width: arrow, height: arrow)
        previous.frame = CGRect(x: grid.minX + Metrics.arrowStep, y: 0, width: arrow, height: arrow)
        next.frame = CGRect(x: grid.maxX - Metrics.arrowStep - arrow, y: 0, width: arrow, height: arrow)
        nextYear.frame = CGRect(x: grid.maxX - arrow, y: 0, width: arrow, height: arrow)
        let titleHeight = title.intrinsicContentSize.height
        title.frame = CGRect(x: previous.frame.maxX, y: (arrow - titleHeight) / 2, width: max(0, next.frame.minX - previous.frame.maxX), height: titleHeight)
        for (column, label) in weekdays.enumerated() {
            let cell = cellFrame(at: column)
            let height = label.intrinsicContentSize.height
            label.frame = CGRect(x: cell.minX, y: Metrics.weekdayTop + (Metrics.weekdayHeight - height) / 2, width: cell.width, height: height)
        }
        for (index, day) in days.enumerated() {
            day.frame = cellFrame(at: index)
        }
    }

    /// The ruled weeks, with a margin round them for the chosen day's halo.
    private var gridFrame: CGRect {
        let inset = Metrics.halo
        let width = max(0, bounds.width - 2 * inset)
        return CGRect(x: inset, y: Metrics.gridTop, width: width, height: Metrics.rowHeight(gridWidth: width) * CGFloat(Metrics.cells / Metrics.columns))
    }

    /// The cell of day `index`, in reading order.
    private func cellFrame(at index: Int) -> CGRect {
        let grid = gridFrame
        let cell = grid.width / CGFloat(Metrics.columns)
        let row = Metrics.rowHeight(gridWidth: grid.width)
        return CGRect(x: grid.minX + CGFloat(index % Metrics.columns) * cell, y: grid.minY + CGFloat(index / Metrics.columns) * row, width: cell, height: row)
    }

    /// The range's tint, the rules round every day of the month, then the chosen day's cell.
    override package func draw(_ dirtyRect: NSRect) {
        let shown = days.indices.filter { cellDates[$0] != nil }
        FabricColor.color(.selectedCardTint).setFill()
        for index in shown where days[index].face?.inRange == true && days[index].face?.chosen != true {
            cellFrame(at: index).fill()
        }
        let rules = NSBezierPath()
        rules.lineWidth = 1
        for index in shown {
            rules.appendRect(cellFrame(at: index))
        }
        FabricColor.color(.profileRule).setStroke()
        rules.stroke()
        guard let chosen = shown.first(where: { days[$0].face?.chosen == true }) else {
            return
        }
        let cell = cellFrame(at: chosen)
        FabricColor.color(.calendarChosenFill).setFill()
        NSBezierPath(roundedRect: cell.insetBy(dx: -1, dy: -1), xRadius: 4, yRadius: 4).fill()
        let halo = NSBezierPath(roundedRect: cell.insetBy(dx: -3, dy: -3), xRadius: 6, yRadius: 6)
        halo.lineWidth = 3
        FabricColor.color(.listFindHalo).setStroke()
        halo.stroke()
        let ring = NSBezierPath(roundedRect: cell.insetBy(dx: -1, dy: -1), xRadius: 4, yRadius: 4)
        ring.lineWidth = 1.5
        FabricColor.color(.listFindRing).setStroke()
        ring.stroke()
        let radius = max(0, min(cell.width, cell.height) / 2 - 5)
        let circle = NSBezierPath(ovalIn: CGRect(x: cell.midX - radius, y: cell.midY - radius, width: 2 * radius, height: 2 * radius))
        circle.lineWidth = 1
        circle.stroke()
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
        previousYear.isEnabled = previous.isEnabled
        nextYear.isEnabled = next.isEnabled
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
        needsDisplay = true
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

    /// Shows the same month a year before, or the first month offered.
    @objc private func previousYearPressed(_ sender: Any?) {
        let earlier = calendar.date(byAdding: .year, value: -1, to: shownMonth) ?? shownMonth
        shownMonth = minDate.map { max(earlier, monthStart(of: $0)) } ?? earlier
        refresh()
    }

    /// Shows the same month a year after, or the last month offered.
    @objc private func nextYearPressed(_ sender: Any?) {
        let later = calendar.date(byAdding: .year, value: 1, to: shownMonth) ?? shownMonth
        shownMonth = maxDate.map { min(later, monthStart(of: $0)) } ?? later
        refresh()
    }

    /// The calendar's measures.
    private enum Metrics {
        /// Days in a week.
        static let columns = 7
        /// Six weeks of days.
        static let cells = 42
        /// The arrows' glyph size.
        static let arrowSize: CGFloat = 17
        /// The arrows' square target, also the title row's height.
        static let arrowTarget: CGFloat = 28
        /// From a year arrow to its month arrow.
        static let arrowStep: CGFloat = 32
        /// The day names' row's top.
        static let weekdayTop: CGFloat = 43
        /// The day names' row.
        static let weekdayHeight: CGFloat = 32
        /// The weeks' top.
        static var gridTop: CGFloat { weekdayTop + weekdayHeight }
        /// Slack's day cell's width.
        static let cellWidth: CGFloat = 43
        /// A week's tallest row.
        static let dayHeight: CGFloat = 41
        /// The margin left round the grid for the chosen day's halo.
        static let halo: CGFloat = 5
        /// The width a grid of square days `cell` wide takes, with its margins.
        static func width(cell: CGFloat) -> CGFloat { cell * CGFloat(columns) + 2 * halo }
        /// A week's row in a grid `gridWidth` wide: square days, no taller than `dayHeight`.
        static func rowHeight(gridWidth: CGFloat) -> CGFloat { min(dayHeight, gridWidth / CGFloat(columns)) }
        /// The whole calendar's height at `width`.
        static func height(width: CGFloat) -> CGFloat { gridTop + rowHeight(gridWidth: width - 2 * halo) * CGFloat(cells / columns) + halo }
    }
}

/// One day of `MonthCalendarView`: its number, in the focus blue while chosen (the calendar draws the cell), bold today,
/// dimmed and refusing outside the offered days, hidden outside the month; VoiceOver reads its whole date.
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
        let ink: ColourRole = face.chosen ? .listFindRing : face.offered ? .bodyText : .metaText
        let font = FabricFont.font(size: FormKit.bodyFont.pointSize, weight: face.today && !face.chosen ? .bold : .regular, design: .standard)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: "\(face.number)", attributes: [.font: font, .foregroundColor: FabricColor.color(ink).withAlphaComponent(face.offered ? 1 : 0.5), .paragraphStyle: paragraph])
        isEnabled = face.offered
        setVoiceOverLabel(face.spoken)
        setVoiceOverValue(face.chosen ? L10n.dateCalendarChosen() : face.inRange ? "In the selected date range" : nil)
        needsDisplay = true
    }
}
