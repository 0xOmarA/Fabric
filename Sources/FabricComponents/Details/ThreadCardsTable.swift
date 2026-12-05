public import AppKit

/// The native thread-card field paints each card and its unread band behind the table's rows.
open class ThreadCardsTable: NSTableView {
    /// The current row intervals of cards ordered from top to bottom.
    package var cardSpans: () -> [ClosedRange<Int>] = { [] }
    /// Intervals tinted as unread within a card.
    package var unreadSpans: () -> [ClosedRange<Int>] = { [] }
    /// The table's semantic activity-card palette.
    private let palette: () -> ActivityCard.Palette

    /// Uses the appearance roles supplied by the host.
    package init(palette: @escaping () -> ActivityCard.Palette) {
        self.palette = palette
        super.init(frame: .zero)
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
            ActivityCard.draw(in: frame, state: .rest, palette: colours, unreadBands: bands, radius: ActivityCardGeometry.threadRadius)
        }
    }
}
