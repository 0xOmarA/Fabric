package import AppKit

/// The neutral activity list with its 46 pt header, table viewport, and empty or failure state (DESIGN.md 3.5.6).
package final class MentionsListPane: ProgrammaticView {
    /// The measured header height.
    private static let headerHeight: CGFloat = 46
    /// Space from each side to the heading.
    private static let headerInset: CGFloat = 16
    /// Clear space below the heading within its band.
    private static let headerBottom: CGFloat = 10
    /// The measured heading frame.
    private static let headingHeight: CGFloat = 26

    /// The native heading the window labels as a heading for VoiceOver.
    package let heading: NSTextField
    package let back = ActionButtonView()
    /// The native viewport that retains the active table's scroll position.
    package let scrollView = NSScrollView()
    private let table: MentionsTable
    /// The same neutral background as the other activity cards.
    private let field: ActivityCardField
    /// The field's colour, which the sidebar continues under its foot notices.
    package let surfaceFill: NSColor
    /// An inline failure can sit over the retained local page.
    private var notice: InlineNoticeView?
    /// The space after the inline failure before the first retained result.
    private static let noticeGap: CGFloat = 8
    /// The scrollable view and its alternate state.
    private let content: ListContentHost

    /// A list with the current appearance's ink and its native table.
    package init(heading: String, font: NSFont, ink: NSColor, fill: NSColor, table: MentionsTable) {
        self.table = table
        self.heading = NSTextField(labelWithString: heading)
        field = ActivityCardField(fill: fill)
        surfaceFill = fill
        content = ListContentHost(content: scrollView)
        super.init(frame: .zero)
        self.heading.font = font
        self.heading.textColor = ink
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        table.autoresizingMask = [.width]
        scrollView.documentView = table
        addSubview(field)
        back.isBordered = false
        back.title = ""
        back.imagePosition = .imageOnly
        back.contentTintColor = ink
        back.isHidden = true
        addSubview(back)
        addSubview(self.heading)
        addSubview(content)
    }

    /// The pane itself holds the keyboard while the empty state covers its table.
    package override var acceptsFirstResponder: Bool { true }

    /// Escape still leaves the list when its last message has gone.
    package override func keyDown(with event: NSEvent) {
        if !table.cancelIfRequested(event) { super.keyDown(with: event) }
    }

    /// Changes the list's visible state while keeping the table's state alive.
    package func show(_ replacement: NSView?) {
        content.show(replacement)
    }

    /// Puts the local-read notice under the heading with the same leading edge.
    package func showInitialFailure(_ notice: InlineNoticeView) {
        content.show(notice, sideInset: Self.headerInset)
    }

    /// Changes the inline notice while retaining the table, cursor and scroll document.
    package func showNotice(_ next: InlineNoticeView?) {
        guard notice !== next else { return }
        notice?.removeFromSuperview()
        notice = next
        if let next { addSubview(next) }
        needsLayout = true
    }

    /// Keeps the same heading and field when the list's body is empty or loading.
    package override func layout() {
        super.layout()
        field.frame = bounds
        let height = max(bounds.height - Self.headerHeight, 0)
        let titleWidth = max(bounds.width - 2 * Self.headerInset, 0)
        let offset: CGFloat = back.isHidden ? 0 : 24
        back.frame = CGRect(x: Self.headerInset - 8, y: height + Self.headerBottom, width: 26, height: Self.headingHeight)
        heading.frame = CGRect(x: Self.headerInset + offset, y: height + Self.headerBottom, width: max(0, titleWidth - offset), height: Self.headingHeight)
        let noticeHeight = notice?.height(forWidth: titleWidth) ?? 0
        notice?.frame = CGRect(x: Self.headerInset, y: height - noticeHeight, width: titleWidth, height: noticeHeight)
        let reserve = noticeHeight > 0 ? noticeHeight + Self.noticeGap : 0
        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(height - reserve, 0))
    }
}

/// The pane's neutral field runs on under the sidebar's foot notices.
extension MentionsListPane: ListSurfacePainting {}

/// Only plain vertical moves can wait for a table's first rows. Resolve them
/// against the visible list, skipping section headings without activating rows.
@MainActor
package final class OpeningSelection {
    private var pending: [NSEvent.SpecialKey]?

    package init() {}

    package func begin() { pending = [] }

    package func take(_ event: NSEvent) -> Bool {
        guard pending != nil, event.type == .keyDown,
              event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
              let key = event.specialKey, key == .downArrow || key == .upArrow else { return false }
        pending?.append(key)
        return true
    }

    package func finish(in table: NSTableView) {
        guard let moves = pending else { return }
        pending = nil
        move(moves, in: table)
    }

    package func move(_ moves: [NSEvent.SpecialKey], in table: NSTableView) {
        if pending != nil {
            pending?.append(contentsOf: moves)
            return
        }
        guard !moves.isEmpty, table.numberOfRows > 0, !table.isHiddenOrHasHiddenAncestor,
              let window = AppKitFormWindow.containing(table), window.firstResponder === table else { return }
        // A newly mounted clip can still have zero height. Scrolling it now
        // would put the selection at the very top, hiding the rows above it.
        window.layoutIfNeeded()
        var target = table.selectedRow
        for key in moves where key == .downArrow || key == .upArrow {
            let step = key == .downArrow ? 1 : -1
            var next = target + step
            while (0..<table.numberOfRows).contains(next) {
                if table.delegate?.tableView?(table, shouldSelectRow: next) != false {
                    target = next
                    break
                }
                next += step
            }
        }
        if target >= 0, target != table.selectedRow {
            table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
            table.scrollRowToVisible(target)
        }
    }
}

/// Keeps the native keyboard cursor and lets Return open the current mention.
package final class MentionsTable: NSTableView {
    package let openingSelection = OpeningSelection()
    /// Uses the same open action as a row click.
    package var onReturn: (Int) -> Void = { _ in }
    /// A grouped list can disclose the selected conversation like a native outline.
    package var onDisclosure: ((_ expand: Bool) -> Void)?
    package var onCancel: (() -> Void)?
    package var onOpenFirst: (() -> Void)?

    /// A plain list whose cards supply their own surfaces and pitch.
    package init() {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("mention"))
        addTableColumn(column)
        headerView = nil
        style = .plain
        intercellSpacing = .zero
        selectionHighlightStyle = .none
        backgroundColor = .clear
        rowHeight = ActivityCardGeometry.mentionHeight
    }

    /// The activity pane creates the table from code.
    package required init?(coder: NSCoder) { nil }

    fileprivate func cancelIfRequested(_ event: NSEvent) -> Bool {
        guard let onCancel, event.keyCode == 53,
              event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty else { return false }
        onCancel()
        return true
    }

    /// Only plain horizontal arrows belong to a disclosure. Leave modified navigation to AppKit.
    package override func keyDown(with event: NSEvent) {
        if openingSelection.take(event) || cancelIfRequested(event) { return }
        if let onDisclosure, selectedRow >= 0, event.keyCode == 123 || event.keyCode == 124,
            event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty {
            onDisclosure(event.keyCode == 124)
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if selectedRow >= 0 { onReturn(selectedRow); return }
            if let onOpenFirst { onOpenFirst(); return }
        }
        super.keyDown(with: event)
    }
}
