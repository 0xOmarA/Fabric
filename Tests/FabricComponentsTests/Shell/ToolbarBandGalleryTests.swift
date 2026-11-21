import AppKit
import FabricComponents
import Testing

/// The same native controls stay in place while the toolbar widens search and mirrors the window.
@MainActor
struct ToolbarBandGalleryTests {
    /// DESIGN 3.3.2 places the resting wide search at 332 and gives it half the space to the trailing edge.
    private static let metrics = ToolbarBandMetrics(
        controlHeight: 28, arrowsFloor: 84, helpTrailing: 21, forwardBeforeSearch: 25, arrowPitch: 32,
        searchWidths: 200...680, searchBeforeHelp: 8, defaultLeading: 332)

    /// The real band mounts the same field in both directions and separates expanded search from Help.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theLiveFieldExpandsAndMirrorsBetweenTheSameButtons(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let back = NSButton()
        back.isEnabled = false
        let forward = NSButton()
        let help = NSButton()
        let search = NSSearchField()
        search.stringValue = "Planning"
        let leadingArrow = try #require(NSImage(systemSymbolName: "arrow.left", accessibilityDescription: "Back"))
        leadingArrow.size = CGSize(width: 12, height: 8)
        let trailingArrow = try #require(NSImage(systemSymbolName: "arrow.right", accessibilityDescription: "Forward"))
        trailingArrow.size = CGSize(width: 14, height: 8)
        for button in [back, forward, help] {
            button.isBordered = false
            button.imagePosition = .imageOnly
        }
        help.image = NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: "Help")
        let band = ToolbarBand(back: back, forward: forward, search: search, help: help, metrics: Self.metrics) { direction in
            direction == .rightToLeft ? (trailingArrow, leadingArrow) : (leadingArrow, trailingArrow)
        }
        band.userInterfaceLayoutDirection = .leftToRight
        band.windowWidth = 1_440
        let size = CGSize(width: 1_440, height: 40)

        // Act
        let resting = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            band.wantsLayer = true
            NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
                band.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            return band
        })
        try FrameGalleryPicture.write(resting, named: "toolbar-band-left-\(appearance)")
        let rest = search.frame
        let historyRest = (back.frame, forward.frame)
        band.expandedSearchWidth = 1_100
        band.userInterfaceLayoutDirection = .rightToLeft
        let expanded = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in band })
        try FrameGalleryPicture.write(expanded, named: "toolbar-band-right-\(appearance)")

        // Assert
        #expect(rest == CGRect(x: 332, y: 6, width: 554, height: 28))
        #expect(historyRest.0.midX == 275 && historyRest.1.midX == 307)
        #expect(search.frame == CGRect(x: 43, y: 6, width: 1_065, height: 28))
        #expect(search.frame.minX - help.frame.maxX == 8)
        #expect(search.userInterfaceLayoutDirection == .rightToLeft)
        #expect(back.image?.size == trailingArrow.size && forward.image?.size == leadingArrow.size)
        #expect(search.stringValue == "Planning" && !back.isEnabled)
        #expect(band.subviews.contains { $0 === search })
        #expect(band.mouseDownCanMoveWindow)
    }

    /// A narrow toolbar item moves the field before shrinking it and keeps Back clear of the window controls.
    @Test func aNarrowItemKeepsTheHistoryAndHelpHitRegions() {
        // Arrange
        let back = NSButton()
        let forward = NSButton()
        let help = NSButton()
        let search = NSSearchField()
        let band = ToolbarBand(back: back, forward: forward, search: search, help: help, metrics: Self.metrics) { _ in (nil, nil) }
        band.userInterfaceLayoutDirection = .leftToRight
        band.frame = CGRect(x: 0, y: 0, width: 310, height: 40)

        // Act
        band.layout()

        // Assert
        #expect(back.frame.minX == 84)
        #expect(search.frame.minX - forward.frame.maxX == 11)
        #expect(search.frame.width == 112)
        #expect(help.frame.minX - search.frame.maxX == 8)
    }
}
