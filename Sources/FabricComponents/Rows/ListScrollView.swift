package import AppKit

/// The list's scroll view: overlay scrollers whatever the pointing device, as Slack's sidebar never gives a scroller
/// track any of its width, so rows keep their geometry (3.4.4) on every Mac.
package final class ListScrollView: NSScrollView {
    /// Installs a list document without taking width for a scroller track or applying window insets.
    package func show(_ document: NSView) {
        hasVerticalScroller = true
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
