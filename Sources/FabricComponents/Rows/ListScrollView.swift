package import AppKit

/// The list's scroll view: overlay scrollers whatever the pointing device, as Slack's sidebar never gives a scroller
/// track any of its width, so rows keep their geometry (3.4.4) on every Mac.
package final class ListScrollView: NSScrollView {
    /// Installs a list document with optional scrollable space after it and no scroller track or window insets.
    package func show(_ document: NSView, endInset: CGFloat = 0) {
        if endInset > 0 { contentView = ListEndClipView(frame: contentView.frame, endInset: endInset) }
        hasVerticalScroller = true
        verticalScroller = SlackScroller(frame: .zero)
        autohidesScrollers = true
        scrollerStyle = .overlay
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        documentView = document
    }

    /// Always overlay: the system's style changes (a mouse plugged in) do not narrow the rows.
    package override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }
}

/// Extends the table's scroll range beyond its last row while the full clip remains available to rows and clicks.
private final class ListEndClipView: NSClipView {
    /// Space after the last row in the document's coordinates.
    private let endInset: CGFloat

    /// A clip with scrollable space after its last row.
    init(frame: NSRect, endInset: CGFloat) {
        self.endInset = endInset
        super.init(frame: frame)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) { nil }

    /// The scrollable extent. The visible clip and hit area still use their native bounds.
    override var documentRect: NSRect {
        extending(super.documentRect)
    }

    /// Measures from the last row and preserves AppKit's minimum extent for short or empty lists.
    private func extending(_ document: NSRect) -> NSRect {
        guard let table = documentView as? NSTableView, table.numberOfRows > 0 else { return document }
        var rect = document
        rect.size.height = max(rect.height, table.rect(ofRow: table.numberOfRows - 1).maxY + endInset)
        return rect
    }
}
