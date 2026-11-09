package import AppKit

/// Where the sticky date pill sits (DESIGN C45, Slack's sticky day pill, `messages/003`, `012`, `015`): once the
/// divider of the topmost visible day has scrolled above the top of the list, its pill stays at the place the divider's
/// own pill takes when the divider's row is the first row, until the next day's divider pushes it up and out.
nonisolated package enum StickyDatePlacement {
    /// The space kept between the sticky pill and the next divider's pill pushing it up.
    package static let pushGap: CGFloat = 4

    /// The middle of the sticky pill, from the top of the visible list, for the topmost visible day whose divider's row
    /// starts at `separatorTop`, with the next day's divider row at `nextSeparatorTop` (nil for the last day), when the
    /// list shows from `visibleTop`, all in the table's flipped coordinates; nil while the divider's row starts at or
    /// below the top, so its own pill shows, and once the next divider has pushed the pill out.
    package static func middle(separatorTop: CGFloat, nextSeparatorTop: CGFloat?, visibleTop: CGFloat) -> CGFloat? {
        guard separatorTop < visibleTop else {
            return nil
        }
        let half = TimelineRowMetrics.datePillHeight / 2
        let resting = TimelineRowMetrics.dayRuleTop + 0.5
        var middle = resting
        if let nextSeparatorTop {
            let nextPillTop = nextSeparatorTop + resting - half - visibleTop
            middle = min(middle, nextPillTop - pushGap - half)
        }
        return middle + half > 0 ? middle : nil
    }
}

/// The sticky date pill's view: the divider's pill without its hairline, over the top of the list. It takes no
/// clicks, so the rows under it keep theirs, and it is no accessibility element (each divider's row reads its day).
package final class StickyDatePillView: NSView {
    /// The pill's marks and label.
    private let drawing = RowTextView()
    /// The label shown, or nil while the pill hides.
    package private(set) var label: String?

    /// A hidden pill.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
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
