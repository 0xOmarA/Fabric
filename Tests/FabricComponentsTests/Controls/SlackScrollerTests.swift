import AppKit
import Testing

@testable import FabricComponents

/// Slack's scroll bar draws its thumb only while the content runs past the pane, as Slack's shows none on a page that
/// fits.
@MainActor
struct SlackScrollerTests {
    /// A scroll view with Slack's always-shown bar over a document `height` tall, laid out in a window.
    static func scroll(documentHeight height: CGFloat) -> (NSScrollView, SlackScroller, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: height))
        SlackScroller.install(in: scroll, tracked: true)
        window.contentView?.addSubview(scroll)
        scroll.tile()
        scroll.reflectScrolledClipView(scroll.contentView)
        let scroller = scroll.verticalScroller as! SlackScroller
        scroller.layoutSubtreeIfNeeded()
        return (scroll, scroller, window)
    }

    /// The thumb layer on `scroller`, the one above its track.
    static func thumb(of scroller: SlackScroller) -> CALayer? {
        scroller.layer?.sublayers?.first { $0.zPosition == 1 }
    }

    /// Content that fits the pane gives no thumb, though the bar shows; taller content gives it back.
    @Test func theThumbShowsOnlyWhileTheContentOverflows() throws {
        // Arrange
        let (_, fitting, fitWindow) = Self.scroll(documentHeight: 100)
        defer { fitWindow.close() }
        let (_, tall, tallWindow) = Self.scroll(documentHeight: 1_000)
        defer { tallWindow.close() }

        // Act
        let fittingThumb = try #require(Self.thumb(of: fitting))
        let tallThumb = try #require(Self.thumb(of: tall))

        // Assert
        #expect(!fitting.overflows)
        #expect(fittingThumb.isHidden)
        #expect(tall.overflows)
        #expect(!tallThumb.isHidden)
    }
}
