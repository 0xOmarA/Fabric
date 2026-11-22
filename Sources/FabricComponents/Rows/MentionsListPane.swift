package import AppKit

/// The neutral activity list with its 46 pt header, table viewport, and empty or failure state (DESIGN.md 3.5.6).
package final class MentionsListPane: NSView {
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
    /// The native viewport that retains the active table's scroll position.
    package let scrollView = NSScrollView()
    /// The same neutral background as the other activity cards.
    private let field: ActivityCardField
    /// The scrollable view and its alternate state.
    private let content: ListContentHost

    /// A list with the current appearance's ink and its native table.
    package init(heading: String, font: NSFont, ink: NSColor, fill: NSColor, table: MentionsTable) {
        self.heading = NSTextField(labelWithString: heading)
        field = ActivityCardField(fill: fill)
        content = ListContentHost(content: scrollView)
        super.init(frame: .zero)
        self.heading.font = font
        self.heading.textColor = ink
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        table.autoresizingMask = [.width]
        scrollView.documentView = table
        addSubview(field)
        addSubview(self.heading)
        addSubview(content)
    }

    /// The host supplies text, colors and rows.
    package required init?(coder: NSCoder) { nil }

    /// Changes the list's visible state while keeping the table's state alive.
    package func show(_ replacement: NSView?) {
        content.show(replacement)
    }

    /// Keeps the same heading and field when the list's body is empty or loading.
    package override func layout() {
        super.layout()
        field.frame = bounds
        let height = max(bounds.height - Self.headerHeight, 0)
        let titleWidth = max(bounds.width - 2 * Self.headerInset, 0)
        heading.frame = CGRect(x: Self.headerInset, y: height + Self.headerBottom, width: titleWidth, height: Self.headingHeight)
        content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        content.layoutSubtreeIfNeeded()
        if let table = scrollView.documentView as? MentionsTable, table.frame.width != scrollView.contentSize.width {
            table.setFrameSize(CGSize(width: scrollView.contentSize.width, height: table.frame.height))
        }
    }
}

/// Keeps the native keyboard cursor and lets Return open the current mention.
package final class MentionsTable: NSTableView {
    /// Uses the same open action as a row click.
    package var onReturn: (Int) -> Void = { _ in }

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

    /// Return or Enter opens the selected row while AppKit handles movement and other keys.
    package override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, selectedRow >= 0 {
            onReturn(selectedRow)
            return
        }
        super.keyDown(with: event)
    }
}
