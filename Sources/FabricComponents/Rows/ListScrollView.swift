package import AppKit

/// The list's scroll view: overlay scrollers whatever the pointing device, as Slack's sidebar never gives a scroller
/// track any of its width, so rows keep their geometry (3.4.4) on every Mac.
package final class ListScrollView: NSScrollView {
    /// A vertical wheel or trackpad gesture. Programmatic scrolls leave the list's hover policy alone.
    package var onWheel: (() -> Void)?

    /// Hit tests arrive in the enclosing view's coordinates.
    private weak var hitTestParent: NSView?

    package override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        hitTestParent = newSuperview
    }

    package override func scrollWheel(with event: NSEvent) {
        if event.scrollingDeltaY != 0 { onWheel?() }
        super.scrollWheel(with: event)
    }

    /// AppKit can claim the bottom inset while a row is still visible through it. Give that
    /// part of the row its normal click, keeping the scroller and actual end padding intact.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit === self, contentInsets.bottom > 0, let documentView, let parent = hitTestParent else { return hit }
        let location = contentView.convert(point, from: parent)
        guard contentView.visibleRect.contains(location), documentView.frame.contains(location) else { return hit }
        return documentView.hitTest(location) ?? hit
    }

    /// Installs a list document with optional scrollable space after it and no scroller track or window insets.
    package func show(_ document: NSView, endInset: CGFloat = 0) {
        if endInset > 0 { contentView = SidebarClipView(frame: contentView.frame) }
        hasVerticalScroller = true
        verticalScroller = SlackScroller(frame: .zero)
        autohidesScrollers = true
        scrollerStyle = .overlay
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        // The native scroll animator and the clip view must use the same end of the document.
        contentInsets.bottom = endInset
        documentView = document
    }

    /// Always overlay: the system's style changes (a mouse plugged in) do not narrow the rows.
    package override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }
}

/// Clamps AppKit's animated scroll positions as well as direct wheel updates at the sidebar's edges.
private final class SidebarClipView: NSClipView {
    override func scroll(to newOrigin: NSPoint) {
        let document = documentRect
        let top = document.minY - contentInsets.top
        let bottom = max(top, document.maxY + contentInsets.bottom - bounds.height)
        super.scroll(to: NSPoint(x: newOrigin.x, y: min(max(newOrigin.y, top), bottom)))
    }
}
