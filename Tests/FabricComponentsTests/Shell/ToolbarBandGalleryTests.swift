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
