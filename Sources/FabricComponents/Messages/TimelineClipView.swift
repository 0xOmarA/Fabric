package import AppKit

/// The transcript's clip view (DESIGN 3.8.1): a list whose rows are shorter than its pane sits at the pane's bottom
/// edge, above the message box, as Slack keeps a short conversation (`states/063`). AppKit keeps the table at least as
/// tall as this view, so the bounds this view shows start above the table by the height its rows leave free
/// (`TimelineTableView.rowsHeight`): the newest row's bottom is the pane's bottom, and older rows that load above push
/// nothing on screen. A list taller than its pane scrolls as any other, and a table with no row is left where it is.
package final class TimelineClipView: NSClipView {
    /// Whether the clip aligned a short list to the bottom. A long list can also have negative bounds during
    /// rubber-banding at the top, so the bounds alone cannot tell whether the reader was at the bottom.
    private var bottomAligned = false

    /// The document's occupied height, or nil when there are no rows to align.
    package var rowsHeight: () -> CGFloat? = { nil }
    /// Room kept above the rows after a short, bottom-aligned list grew in place (a message opened with Show More):
    /// the bounds may stay this far above the table, so the opened message keeps its place, until the reader scrolls
    /// down into the rows (DECISIONS rule 4).
    package var heldTopSpace: CGFloat = 0

    /// The bounds AppKit proposes, moved up by the height the rows leave free when there are rows and they are shorter
    /// than the pane.
    package override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        if let free = freeHeight(in: bounds), free > 0 {
            bounds.origin.y = -free
            return bounds
        }
        if heldTopSpace > 0 {
            if proposedBounds.origin.y < 0 {
                bounds.origin.y = max(proposedBounds.origin.y, -heldTopSpace)
            } else if proposedBounds.origin.y > 0 {
                // The reader scrolled into the rows: the room goes. A proposal of exactly 0 is AppKit's own relayout.
                heldTopSpace = 0
            }
        }
        return bounds
    }

    /// Moves the bounds after the rows changed height (AppKit constrains the bounds only when they are asked to move,
    /// and the table, at least as tall as this view, does not change size): to the rows' new place while they are
    /// shorter than the pane, and to the rows' end when they grew past it from there (the reader read the newest row).
    /// Nothing moves for a list that was already taller than its pane, or for a table with no row.
    package func followRows(in bounds: NSRect) {
        if heldTopSpace > 0 {
            // The reader's opened message holds the place; the rows are not followed to their end meanwhile.
            bottomAligned = false
            return
        }
        guard let free = freeHeight(in: bounds) else {
            bottomAligned = false
            return
        }
        let wasBottomAligned = bottomAligned
        bottomAligned = free > 0
        let wanted: CGFloat
        if free > 0 {
            wanted = -free
        } else if wasBottomAligned, bounds.origin.y < 0 {
            wanted = -free
        } else {
            return
        }
        guard abs(wanted - bounds.origin.y) > 0.01 else {
            return
        }
        scroll(to: NSPoint(x: bounds.origin.x, y: wanted))
        enclosingScrollView?.reflectScrolledClipView(self)
    }

    /// The height the table's rows leave free in `bounds`; nil while the table has no row.
    private func freeHeight(in bounds: NSRect) -> CGFloat? {
        guard let rowsHeight = rowsHeight() else {
            return nil
        }
        return bounds.height - rowsHeight
    }
}
