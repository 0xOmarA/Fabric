import AppKit
import FabricUI
import Testing

/// The rail's space region fades its clipped edges over the half gap between tiles, 10 pt (DESIGN.md 3.3.4): the bottom
/// while tiles lie below the visible part, the top once tiles are scrolled past it, neither when every tile fits. The
/// fades lie over the region's first and last 10 pt and take no clicks.
@MainActor
struct RailFadeTests {
    /// A rail 860 pt tall (the window's 900 minus the band) hosting a region whose document is `documentHeight` tall.
    static func rail(documentHeight: CGFloat) -> (RailView, NSScrollView) {
        let rail = RailView()
        rail.frame = CGRect(x: 0, y: 0, width: 72, height: 860)
        let region = NSScrollView()
        region.hasVerticalScroller = false
        region.documentView = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 72, height: documentHeight))
        rail.showSpaces(region)
        rail.layoutSubtreeIfNeeded()
        return (rail, region)
    }

    /// Overflowing tiles show the bottom fade at rest, both fades scrolled to the middle and the top fade alone at the
    /// end; a region whose tiles fit shows neither.
    @Test func railFadesItsClippedSpaceEdges() {
        // Arrange
        let (rail, region) = Self.rail(documentHeight: 1_000)
        let (fitting, _) = Self.rail(documentHeight: 200)

        // Act
        let atRest = (top: rail.topFade.isHidden, bottom: rail.bottomFade.isHidden)
        let regionFrame = region.frame
        let bottomFrame = rail.bottomFade.frame
        let topFrame = rail.topFade.frame
        region.contentView.scroll(to: NSPoint(x: 0, y: 200))
        let middle = (top: rail.topFade.isHidden, bottom: rail.bottomFade.isHidden)
        let end = 1_000 - region.contentView.bounds.height
        region.contentView.scroll(to: NSPoint(x: 0, y: end))
        let atEnd = (top: rail.topFade.isHidden, bottom: rail.bottomFade.isHidden)

        // Assert
        #expect(atRest == (top: true, bottom: false))
        #expect(middle == (top: false, bottom: false))
        #expect(atEnd == (top: false, bottom: true))
        #expect(fitting.topFade.isHidden && fitting.bottomFade.isHidden)
        #expect(bottomFrame == CGRect(x: 0, y: regionFrame.maxY - 10, width: 72, height: 10))
        #expect(topFrame == CGRect(x: 0, y: regionFrame.minY, width: 72, height: 10))
        #expect(rail.bottomFade.hitTest(NSPoint(x: 36, y: bottomFrame.midY)) == nil)
    }
}
