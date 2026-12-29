public import AppKit

/// Thread replies need the same measured row placement as the conversation. Inserting
/// an unread divider above the viewport can otherwise stack two replies at the bottom.
open class ThreadCardsTable: TimelineTableSurface {
    /// The current row intervals of cards ordered from top to bottom.
    package var cardSpans: () -> [ClosedRange<Int>] = { [] }
    /// The card whose full conversation is visible beside the list.
    package var isOpenBeside: (Int) -> Bool = { _ in false }
    /// Intervals tinted as unread within a card.
    package var unreadSpans: () -> [ClosedRange<Int>] = { [] }
    /// The row whose band takes the hovered message's wash, a card's top over its hovered root, as Slack's wash runs up
    /// to the card's edge; and the wash.
    package var washedRow: (row: Int, wash: NSColor)? {
        didSet {
            for row in [oldValue?.row, washedRow?.row].compactMap({ $0 }) where row < numberOfRows {
                setNeedsDisplay(rect(ofRow: row))
            }
        }
    }
    /// The table's semantic activity-card palette.
    private let palette: () -> ActivityCard.Palette

    /// Uses the appearance roles supplied by the host.
    package init(palette: @escaping () -> ActivityCard.Palette) {
        self.palette = palette
        super.init()
    }

    /// The Threads view supplies live card spans in code.
    public required init?(coder: NSCoder) { nil }

    /// Clips drawing to visible cards and to each card's own unread intervals.
    override public func drawBackground(inClipRect clipRect: NSRect) {
        let colours = palette()
        let unread = unreadSpans()
        for span in cardSpans() where span.upperBound < numberOfRows {
            let frame = rect(ofRow: span.lowerBound).union(rect(ofRow: span.upperBound))
            guard frame.intersects(clipRect) else { continue }
            let bands = unread.compactMap { band -> CGRect? in
                guard span.contains(band.lowerBound), span.contains(band.upperBound) else { return nil }
                return rect(ofRow: band.lowerBound).union(rect(ofRow: band.upperBound))
            }
            var washes: [CGRect] = []
            if let washed = washedRow, span.contains(washed.row) { washes = [rect(ofRow: washed.row)] }
            ActivityCard.draw(
                in: frame, state: isOpenBeside(span.lowerBound) ? .selected : .rest, palette: colours,
                unreadBands: bands, washBands: washes, wash: washedRow?.wash,
                radius: ActivityCardGeometry.threadRadius)
        }
    }
}
