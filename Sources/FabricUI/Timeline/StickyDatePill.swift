package import AppKit

/// Where the sticky date pill sits (DESIGN C45, Slack's sticky day pill, `messages/003`, `012`, `015`): once the
/// divider of the topmost visible day has scrolled above the top of the list, its pill stays at the place the divider's
/// own pill takes when the divider's row is the first row. It belongs to its day, as Slack's sticky pill belongs to its
/// day's messages: its bottom never passes the day's last row, so the next day's divider pushes it up and out under the
/// list's top edge, and while only a sliver of the day is left the pill shows no more than that sliver. It never stands
/// beside the next day's pill.
nonisolated package enum StickyDatePlacement {
    /// Whether the inline pill fits below the strip occupied by the unread bar and its gap from the header.
    package static func inlinePillClearsUnreadBar(separatorTop: CGFloat, viewportTop: CGFloat, cover: CGFloat) -> Bool {
        let pillTop = separatorTop + TimelineRowMetrics.dayRuleTop + 0.5 - TimelineRowMetrics.datePillHeight / 2
        return pillTop >= viewportTop + cover
    }

    /// The middle of the sticky pill, from the top of the visible list, for the topmost visible day whose divider's row
    /// starts at `separatorTop`, with the next day's divider row at `nextSeparatorTop` (nil for the last day), when the
    /// list shows from `visibleTop`, all in the table's flipped coordinates; nil while the divider's row starts at or
    /// below the top, so its own pill shows, and once the day's rows have left the list. The pill may start above the
    /// list's top, where its view clips it.
    package static func middle(separatorTop: CGFloat, nextSeparatorTop: CGFloat?, visibleTop: CGFloat) -> CGFloat? {
        guard separatorTop < visibleTop else {
            return nil
        }
        let half = TimelineRowMetrics.datePillHeight / 2
        var middle = TimelineRowMetrics.dayRuleTop + 0.5
        if let nextSeparatorTop {
            middle = min(middle, nextSeparatorTop - visibleTop - half)
        }
        return middle + half > 0 ? middle : nil
    }

    /// Whether the sticky pill at `pill` shows over rows whose words lie at `text` (DESIGN C45, owner decision on
    /// 2026-11-10's round 3: Slack's pill floats over its rows while they scroll under it, and at rest text never meets
    /// the pill): always while the list scrolls; at rest only where it lies over no words.
    package static func shows(pill: CGRect, overText text: [CGRect], scrolling: Bool) -> Bool {
        scrolling || !text.contains { $0.intersects(pill) }
    }
}

/// The sticky date pill's view: the divider's pill without its hairline, over the top of the list. It clips to its
/// bounds, which start at the list's top, so a pill being pushed out slides under the list's top edge and never draws
/// over the channel header. It takes no clicks, so the rows under it keep theirs, and it is no accessibility element
/// (each divider's row reads its day).
package final class StickyDatePillView: NSView {
    /// The pill's marks and label.
    private let drawing = RowTextView()
    /// The label shown, or nil while the pill hides.
    package private(set) var label: String?

    /// A hidden pill.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        addSubview(drawing)
        isHidden = true
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    package override var isFlipped: Bool {
        true
    }

    /// Never the target of a click.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Shows `label`'s pill centred across the view with its middle `middle` from the view's top, or hides the pill.
    package func show(_ label: String?, middle: CGFloat) {
        self.label = label
        guard let label else {
            isHidden = true
            return
        }
        isHidden = false
        drawing.frame = bounds
        let pill = TimelineRowLines.datePill(label: label, centredIn: bounds.width, on: middle)
        drawing.show(pill.lines, marks: pill.marks)
    }
}
