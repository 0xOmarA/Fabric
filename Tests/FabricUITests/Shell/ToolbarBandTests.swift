import AppKit
import FabricUI
import Testing

/// The band's controls as Slack's title bar places them (DESIGN.md 3.3.2): Show Sidebar at x 84, the search field from
/// the conversation's leading edge with three fifths of the room to the window's trailing edge, Forward's centre 25 pt
/// before the field and Back's 32 pt before Forward's, and a floor that keeps Back clear of Show Sidebar when the list
/// pane is collapsed. Read in window coordinates from a band laid out in a borderless window.
@MainActor
struct ToolbarBandTests {
    /// A band filling a borderless window `width` wide from x 0, its conversation starting at `contentLeading`.
    static func band(windowWidth width: CGFloat, contentLeading: CGFloat) -> (ToolbarBandView, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        let band = ToolbarBandView()
        band.frame = CGRect(x: 0, y: 0, width: width, height: 28)
        window.contentView?.addSubview(band)
        band.contentLeading = contentLeading
        band.windowWidth = width
        band.layoutSubtreeIfNeeded()
        return (band, window)
    }

    /// At 1440 pt with the list pane at its 260 pt default the field starts at x 332, where the conversation does, and
    /// is 665 pt wide; the arrows sit 25 and 57 pt before it and Show Sidebar at x 84. With the list pane collapsed the
    /// field moves to the floor that keeps Back clear of Show Sidebar; in a 760 pt window it keeps the share of what is
    /// left, and at 1680 it stops at 680 pt.
    @Test func bandPlacesItsControlsAsSlacksTitleBar() {
        // Arrange
        let (wide, wideWindow) = Self.band(windowWidth: 1_440, contentLeading: 332)
        let (collapsed, collapsedWindow) = Self.band(windowWidth: 1_440, contentLeading: 72)
        let (narrow, narrowWindow) = Self.band(windowWidth: 760, contentLeading: 332)
        let (widest, widestWindow) = Self.band(windowWidth: 1_680, contentLeading: 332)

        // Act
        let field = wide.searchField.frame
        let forwardCentre = wide.forward.frame.midX
        let backCentre = wide.back.frame.midX
        let collapsedField = collapsed.searchField.frame
        let collapsedBack = collapsed.back.frame

        // Assert
        #expect(field == CGRect(x: 332, y: 0, width: 665, height: 28))
        #expect(forwardCentre == 307)
        #expect(backCentre == 275)
        #expect(wide.sidebarButton.frame == CGRect(x: 84, y: 0, width: 28, height: 28))
        #expect(collapsedField.minX == 187)
        #expect(collapsedBack.minX >= collapsed.sidebarButton.frame.maxX + 4)
        #expect(narrow.searchField.frame.width == 257)
        #expect(widest.searchField.frame.width == 680)
        withExtendedLifetime([wideWindow, collapsedWindow, narrowWindow, widestWindow]) {}
    }

    /// The field follows the conversation's leading edge as the list pane is dragged, and Back and Forward follow it.
    @Test func searchFieldFollowsTheListPane() {
        // Arrange
        let (band, window) = Self.band(windowWidth: 1_440, contentLeading: 332)

        // Act
        band.contentLeading = 420
        band.layoutSubtreeIfNeeded()

        // Assert
        #expect(band.searchField.frame.minX == 420)
        #expect(band.forward.frame.midX == 395)
        withExtendedLifetime(window) {}
    }

    /// Nothing in the band is glass or bezelled: the arrows and Show Sidebar are plain glyph buttons, a disabled arrow
    /// draws at 42 percent, and the field draws Slack's flat fill with no bezel.
    @Test func bandControlsArePlain() {
        // Arrange
        let (band, window) = Self.band(windowWidth: 1_440, contentLeading: 332)

        // Act
        band.forward.isEnabled = false

        // Assert
        #expect([band.sidebarButton, band.back, band.forward].allSatisfy { !$0.isBordered })
        #expect(band.forward.alphaValue == 0.42)
        #expect(band.back.alphaValue == 1)
        #expect(band.searchField.isBezeled == false)
        #expect(band.searchField.drawsBackground == false)
        #expect(band.subviews.allSatisfy { !($0 is NSGlassEffectView) })
        withExtendedLifetime(window) {}
    }
}
