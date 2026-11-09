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

    /// When the toolbar gives the band less room than its window positions need (an item 240 pt wide that starts after
    /// the traffic lights, at x 78), the field does not shrink to nothing: it keeps 123 pt, ending 8 pt inside the band
    /// from the arrows' floor, and Back and Forward stay before it, clear of Show Sidebar.
    @Test func narrowBandKeepsTheSearchField() {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1_440, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        let band = ToolbarBandView()
        band.frame = CGRect(x: 78, y: 0, width: 240, height: 28)
        window.contentView?.addSubview(band)
        band.contentLeading = 332
        band.windowWidth = 1_440

        // Act
        band.layoutSubtreeIfNeeded()

        // Assert
        let field = band.searchField.frame
        #expect(abs(field.width - 123) < 0.01, "\(field)")
        #expect(abs(field.maxX - 232) < 0.01, "\(field)")
        #expect(band.forward.frame.maxX <= field.minX)
        #expect(band.back.frame.minX >= band.sidebarButton.frame.maxX + 4)
        withExtendedLifetime(window) {}
    }

    /// While a query is typed, the field editor sits where the placeholder is drawn: 29 pt in from the field's leading
    /// edge, after the magnifier, one line high and centred on the field's 28 pt, ending before the clear button; never
    /// over the whole field, where the query would cover the magnifier at the field's top corner.
    @Test func typedQueryStartsWhereThePlaceholderDoes() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1_440, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let band = ToolbarBandView()
        band.frame = CGRect(x: 0, y: 100, width: 1_440, height: 28)
        window.contentView?.addSubview(band)
        band.contentLeading = 332
        band.windowWidth = 1_440
        band.layoutSubtreeIfNeeded()
        let field = band.searchField
        field.placeholderString = "Search all of example.org"
        let placeholder = try #require((field.cell as? NSSearchFieldCell)?.searchTextRect(forBounds: field.bounds))

        // Act
        window.makeFirstResponder(field)
        field.stringValue = "glass"
        let editor = try #require(field.currentEditor())
        let frame = editor.convert(editor.bounds, to: field)
        window.close()

        // Assert
        #expect(frame.minX == placeholder.minX, "\(frame) against \(placeholder)")
        #expect(placeholder.minX == BandSearchField.textInset)
        #expect(abs(frame.midY - field.bounds.midY) <= 0.5, "\(frame)")
        #expect(frame.height <= placeholder.height, "\(frame) against \(placeholder)")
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

    /// The band's ink as Slack's title bar (shell/002 and shell/063 at 2x), drawn offscreen in light over the field:
    /// Show Sidebar is Slack's 17 x 15 pt panel, Back's arrow 14 pt wide, and the search field is filled with
    /// `bandSearchFill`, its magnifier's ink 9 pt and its placeholder's 31.5 pt from its leading edge.
    @Test func bandInkMatchesSlacksTitleBar() throws {
        // Arrange
        let field = SRGBValue(hex: 0x4A154B)
        let host = SurfaceHost(colour: field, size: CGSize(width: 1_440, height: 28))
        host.appearance = NSAppearance(named: .aqua)
        let band = ToolbarBandView()
        band.frame = host.bounds
        host.addSubview(band)
        band.contentLeading = 332
        band.windowWidth = 1_440
        band.searchField.placeholderString = "Search example.org"
        band.layoutSubtreeIfNeeded()

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: host))
        let fill = FabricColor.resolved(.bandSearchFill, in: .light)
        func runs(over background: SRGBValue, from start: CGFloat, to end: CGFloat) -> [ClosedRange<CGFloat>] {
            var found: [ClosedRange<CGFloat>] = []
            for column in Int(start * 2)..<Int(end * 2) where (8..<48).contains(where: { grid[x: column, y: $0].deltaE(to: background) > 20 }) {
                let x = CGFloat(column) / 2
                if let last = found.last, x - last.upperBound <= 2 {
                    found[found.count - 1] = last.lowerBound...(x + 0.5)
                } else {
                    found.append(x...(x + 0.5))
                }
            }
            return found
        }
        let toggle = runs(over: field, from: band.sidebarButton.frame.minX, to: band.sidebarButton.frame.maxX)
        let back = runs(over: field, from: band.back.frame.minX, to: band.back.frame.maxX)
        let search = band.searchField.frame
        let inField = runs(over: fill, from: search.minX + 1, to: search.minX + 120)

        // Assert
        #expect(grid[x: Int(search.midX * 2), y: 4].deltaE(to: fill) < 1.5, "\(String(grid[x: Int(search.midX * 2), y: 4].hex, radix: 16))")
        #expect(toggle.count == 1 && abs((toggle[0].upperBound - toggle[0].lowerBound) - 17) <= 0.5, "\(toggle)")
        #expect(back.count == 1 && abs((back[0].upperBound - back[0].lowerBound) - 14) <= 0.5, "\(back)")
        #expect(inField.count >= 2, "\(inField)")
        #expect(abs(inField[0].lowerBound - search.minX - 9) <= 0.5, "\(inField)")
        #expect(abs(inField[1].lowerBound - search.minX - 31.5) <= 0.5, "\(inField)")
    }
}
