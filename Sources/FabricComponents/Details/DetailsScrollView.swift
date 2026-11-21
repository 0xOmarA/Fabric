public import AppKit

/// A clear details viewport that fits a document to AppKit's available width, including legacy scrollers.
open class DetailsScrollView: NSScrollView {
    /// The document's measured height at the current clip width, when the host fits it as one view.
    private let fittedHeight: ((CGFloat) -> CGFloat)?

    /// Installs a document, optionally sizing it to its content or the full viewport.
    package init(document: NSView, fittedHeight: ((CGFloat) -> CGFloat)? = nil) {
        self.fittedHeight = fittedHeight
        super.init(frame: .zero)
        hasVerticalScroller = true
        drawsBackground = false
        documentView = document
    }

    /// The Members and Threads lists show the same field around their native table rows.
    package convenience init(rows: NSTableView) {
        self.init(document: rows)
        backgroundColor = .clear
        rows.backgroundColor = .clear
    }

    /// The details host supplies its document in code.
    public required init?(coder: NSCoder) { nil }

    /// Refits at every scroller or viewport change, even when the containing sheet did not lay out again.
    override open func tile() {
        super.tile()
        if let fittedHeight, let documentView {
            let width = contentSize.width
            documentView.frame = CGRect(x: 0, y: 0, width: width, height: max(fittedHeight(width), contentSize.height))
        }
    }
}
