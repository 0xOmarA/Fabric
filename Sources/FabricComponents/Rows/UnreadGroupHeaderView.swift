package import AppKit

/// One conversation's header in the Unreads view (Slack's All unreads): a caret that opens or collapses the group, the
/// conversation's mark and name, how many of its messages are unread, and Mark as read at the trailing edge. The caret
/// and Mark as read are native buttons, so a click, the keyboard and VoiceOver reach them alike; the host supplies the
/// words, the symbols, the ink and what each does.
package final class UnreadGroupHeaderView: FlippedProgrammaticView {
    package static let height = UnreadGroupMetrics.headerHeight
    /// In a narrow list the name gets its own line above the count and action.
    package static func height(forWidth width: CGFloat) -> CGFloat {
        width < 244 ? 50 : ActivityCardGeometry.readingWidth(width) ? 46 : height
    }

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
    package var onMarkRead: () -> Void = {}

    /// A header with the host's words, symbols and ink.
    package init(
        title: String, count: String, markReadTitle: String, markReadImage: NSImage?, caret caretImage: NSImage?, mark markImage: NSImage?,
        titleFont: NSFont, countFont: NSFont, ink: NSColor, secondaryInk: NSColor, actionInk: NSColor
    ) {
        self.title = NSTextField(labelWithString: title)
        self.count = NSTextField(labelWithString: count)
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: UnreadGroupMetrics.headerHeight))
        self.title.font = titleFont
        self.title.textColor = ink
        self.title.lineBreakMode = .byTruncatingMiddle
        self.title.maximumNumberOfLines = 1
        self.title.toolTip = title
        self.count.font = countFont
        self.count.textColor = secondaryInk
        caret.isBordered = false
        caret.image = caretImage
        caret.imagePosition = .imageOnly
        caret.title = ""
        caret.contentTintColor = secondaryInk
        caret.target = self
        caret.action = #selector(toggled(_:))
        mark.image = markImage
        mark.contentTintColor = secondaryInk
        mark.setAccessibilityElement(false)
        markRead.isBordered = false
        markRead.title = markReadTitle
        markRead.image = markReadImage
        markRead.imagePosition = .noImage
        markRead.font = countFont
        markRead.contentTintColor = actionInk
        markRead.attributedTitle = NSAttributedString(string: markReadTitle, attributes: [.font: countFont, .foregroundColor: actionInk])
        markRead.target = self
        markRead.action = #selector(markedRead(_:))
        for view in [caret, mark, self.title, self.count, markRead] as [NSView] {
            addSubview(view)
        }
    }

    /// Caret, mark, name and count from the leading edge; Mark as read at the trailing edge, never covered by the name.
    override package func layout() {
        super.layout()
        let metrics = UnreadGroupMetrics.self
        let stacked = bounds.width < 244
        let middle = stacked ? 14 : bounds.height / 2
        let inset: CGFloat = stacked ? 8 : metrics.inset
        let gap: CGFloat = stacked ? 4 : metrics.gap
        caret.frame = CGRect(x: inset, y: middle - metrics.caretSide / 2, width: metrics.caretSide, height: metrics.caretSide)
        var x = caret.frame.maxX + gap
        if mark.image != nil {
            mark.isHidden = false
            mark.frame = CGRect(x: x, y: middle - metrics.markSide / 2, width: metrics.markSide, height: metrics.markSide)
            x = mark.frame.maxX + gap
        } else {
            mark.isHidden = true
        }
        let compact = !stacked && bounds.width < 328 && markRead.image != nil
        let position: NSControl.ImagePosition = compact ? .imageOnly : .noImage
        if markRead.imagePosition != position { markRead.imagePosition = position }
        let action = compact ? CGSize(width: 26, height: 26) : markRead.intrinsicContentSize
        let lower = stacked ? bounds.height - 15 : middle
        markRead.frame = CGRect(
            x: bounds.width - inset - ceil(action.width), y: lower - ceil(action.height) / 2, width: ceil(action.width), height: ceil(action.height))
        let countSize = count.intrinsicContentSize
        let titleHeight = ceil(title.intrinsicContentSize.height)
        let end = markRead.frame.minX - (ActivityCardGeometry.readingWidth(bounds.width) ? 16 : gap) - ceil(countSize.width)
        let room = max((stacked ? bounds.width - inset : end - gap) - x, 0)
        title.frame = CGRect(x: x, y: middle - titleHeight / 2, width: room, height: titleHeight)
        count.frame = CGRect(
            x: stacked ? min(x, end) : end, y: lower - ceil(countSize.height) / 2, width: ceil(countSize.width), height: ceil(countSize.height))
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
