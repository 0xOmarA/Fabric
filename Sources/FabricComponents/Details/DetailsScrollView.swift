public import AppKit

/// A clear details viewport that fits a document to AppKit's available width, including legacy scrollers.
open class DetailsScrollView: NSScrollView {
    /// The document's measured height at the current clip width, when the host fits it as one view.
    private let fittedHeight: ((CGFloat) -> CGFloat)?
    /// Whether the scroller always overlays, as in Slack's channel details dialog.
    private let alwaysOverlay: Bool

    /// Installs a document, optionally sizing it to its content or the full viewport.
    package init(document: NSView, fittedHeight: ((CGFloat) -> CGFloat)? = nil, alwaysOverlay: Bool = false) {
        self.fittedHeight = fittedHeight
        self.alwaysOverlay = alwaysOverlay
        super.init(frame: .zero)
        hasVerticalScroller = true
        if alwaysOverlay {
            verticalScroller = SlackScroller(frame: .zero)
            autohidesScrollers = true
            scrollerStyle = .overlay
        }
        drawsBackground = false
        documentView = document
    }

    /// Keeps an always-overlay scroller from taking a track's width when the system prefers legacy scrollers.
    override open var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = alwaysOverlay ? .overlay : newValue }
    }

    /// The Members and Threads lists show the same field around their native table rows.
    package convenience init(rows: NSTableView, alwaysOverlay: Bool = false) {
        self.init(document: rows, alwaysOverlay: alwaysOverlay)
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
