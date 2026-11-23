package import AppKit

/// One conversation's header in the Unreads view (Slack's All unreads): a caret that opens or collapses the group, the
/// conversation's mark and name, how many of its messages are unread, and Mark as read at the trailing edge. The caret
/// and Mark as read are native buttons, so a click, the keyboard and VoiceOver reach them alike; the host supplies the
/// words, the symbols, the ink and what each does.
package final class UnreadGroupHeaderView: NSView {
    /// The header's height in the list.
    package static let height = UnreadGroupMetrics.headerHeight

    /// Opens or collapses the group.
    package let caret = ActionButtonView()
    /// The conversation's mark: a person or the room's access glyph.
    private let mark = NSImageView()
    /// The conversation's name.
    package let title: NSTextField
    /// How many messages are unread.
    package let count: NSTextField
    /// Marks the conversation read.
    package let markRead = ActionButtonView()
    /// What the caret does.
    package var onToggle: () -> Void = {}
    /// What Mark as read does.
    package var onMarkRead: () -> Void = {}

    /// A header with the host's words, symbols and ink.
    package init(
        title: String, count: String, markReadTitle: String, caret caretImage: NSImage?, caretLabel: String, mark markImage: NSImage?,
        titleFont: NSFont, countFont: NSFont, ink: NSColor, secondaryInk: NSColor, actionInk: NSColor
    ) {
        self.title = NSTextField(labelWithString: title)
        self.count = NSTextField(labelWithString: count)
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: UnreadGroupMetrics.headerHeight))
        self.title.font = titleFont
        self.title.textColor = ink
        self.title.lineBreakMode = .byTruncatingTail
        self.count.font = countFont
        self.count.textColor = secondaryInk
        caret.isBordered = false
        caret.image = caretImage
        caret.imagePosition = .imageOnly
        caret.title = ""
        caret.contentTintColor = secondaryInk
        caret.setAccessibilityLabel(caretLabel)
        caret.target = self
        caret.action = #selector(toggled(_:))
        mark.image = markImage
        mark.contentTintColor = secondaryInk
        mark.setAccessibilityElement(false)
        markRead.isBordered = false
        markRead.title = markReadTitle
        markRead.font = countFont
        markRead.contentTintColor = actionInk
        markRead.attributedTitle = NSAttributedString(string: markReadTitle, attributes: [.font: countFont, .foregroundColor: actionInk])
        markRead.target = self
        markRead.action = #selector(markedRead(_:))
        for view in [caret, mark, self.title, self.count, markRead] as [NSView] {
            addSubview(view)
        }
    }

    /// Headers are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Top-left origin, as the list's rows.
    override package var isFlipped: Bool { true }

    /// Caret, mark, name and count from the leading edge; Mark as read at the trailing edge, never covered by the name.
    override package func layout() {
        super.layout()
        let metrics = UnreadGroupMetrics.self
        let middle = bounds.height / 2
        caret.frame = CGRect(x: metrics.inset, y: middle - metrics.caretSide / 2, width: metrics.caretSide, height: metrics.caretSide)
        var x = caret.frame.maxX + metrics.gap
        if mark.image != nil {
            mark.isHidden = false
            mark.frame = CGRect(x: x, y: middle - metrics.markSide / 2, width: metrics.markSide, height: metrics.markSide)
            x = mark.frame.maxX + metrics.gap
        } else {
            mark.isHidden = true
        }
        let action = markRead.intrinsicContentSize
        markRead.frame = CGRect(
            x: bounds.width - metrics.inset - ceil(action.width), y: middle - ceil(action.height) / 2, width: ceil(action.width), height: ceil(action.height))
        let countSize = count.intrinsicContentSize
        let titleHeight = ceil(title.intrinsicContentSize.height)
        let room = max(markRead.frame.minX - metrics.gap - x - ceil(countSize.width) - metrics.gap, 0)
        title.frame = CGRect(x: x, y: middle - titleHeight / 2, width: min(ceil(title.intrinsicContentSize.width), room), height: titleHeight)
        count.frame = CGRect(
            x: title.frame.maxX + metrics.gap, y: middle - ceil(countSize.height) / 2, width: ceil(countSize.width), height: ceil(countSize.height))
    }

    /// The caret was pressed.
    @objc private func toggled(_ sender: Any?) {
        onToggle()
    }

    /// Mark as read was pressed.
    @objc private func markedRead(_ sender: Any?) {
        onMarkRead()
    }
}
