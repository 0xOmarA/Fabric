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

    /// The pointer counts as in the pane only over the scroll view itself, not over a header above it that the scroll
    /// view's visible rect reaches, so the thumb stays away while the pointer is on the header; a new size follows.
    @Test func thePaneIsTheScrollViewsOwnBounds() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 250))
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 1_000))
        SlackScroller.install(in: scroll)
        window.contentView?.addSubview(scroll)
        scroll.tile()
        let scroller = try #require(scroll.verticalScroller as? SlackScroller)
        let area = { scroll.trackingAreas.first { $0.owner === scroller } }

        // Act
        let first = try #require(area())
        scroll.setFrameSize(NSSize(width: 300, height: 200))
        scroll.tile()
        let resized = try #require(area())

        // Assert
        #expect(first.rect == NSRect(x: 0, y: 0, width: 300, height: 250))
        #expect(!first.options.contains(.inVisibleRect))
        #expect(resized.rect == NSRect(x: 0, y: 0, width: 300, height: 200))
    }
}
