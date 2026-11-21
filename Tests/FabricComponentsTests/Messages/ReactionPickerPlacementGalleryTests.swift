import AppKit
import FabricComponents
import Testing

/// The picker keeps its whole category strip below the search band even at the shortest window height.
@MainActor
struct ReactionPickerPlacementGalleryTests {
    /// An anchor near the foot of the minimum-height window clamps above it, clear of the toolbar.
    @Test(arguments: [false, true])
    func theTopMarginStartsBelowTheToolbarInEitherCoordinateSystem(flipped: Bool) {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 760, height: 480)
        let size = CGSize(width: 344, height: 420)
        let anchor = CGRect(x: 470, y: flipped ? 398 : 62, width: 28, height: 20)

        // Act
        let frame = ReactionPickerPlacement.frame(of: size, from: anchor, in: window, toolbarHeight: 40, flipped: flipped)
        let distanceFromTop = flipped ? frame.minY : window.maxY - frame.maxY

        // Assert
        #expect(distanceFromTop == 48)
        #expect(frame.size == size)
        #expect(frame.maxX == window.maxX - 8)
    }

    /// When a card fits below its opener it keeps the anchor and the four-point gap.
    @Test func anAnchorWithRoomUnderItKeepsItsGap() {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 344, height: 420)
        let anchor = CGRect(x: 332, y: 190, width: 24, height: 20)

        // Act
        let frame = ReactionPickerPlacement.frame(of: size, from: anchor, in: window, toolbarHeight: 40, flipped: true)

        // Assert
        #expect(frame == CGRect(x: 332, y: 214, width: 344, height: 420))
    }

    /// The category strip is exposed below the title band at minimum height.
    @Test func thePickerRendersBelowTheTitleBand() throws {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 760, height: 480)
        let size = CGSize(width: 344, height: 420)
        let anchor = CGRect(x: 470, y: 62, width: 28, height: 20)
        let frame = ReactionPickerPlacement.frame(of: size, from: anchor, in: window, toolbarHeight: 40, flipped: false)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: window.size, appearance: .light) { _ in
            let host = NSView()
            let title = NSView(frame: CGRect(x: 0, y: 440, width: 760, height: 40))
            let picker = NSView(frame: frame)
            title.wantsLayer = true
            picker.wantsLayer = true
            title.layer?.backgroundColor = NSColor(srgbRed: 0.22, green: 0.12, blue: 0.28, alpha: 1).cgColor
            picker.layer?.backgroundColor = NSColor.white.cgColor
            let category = NSTextField(labelWithString: "Smileys   People   Nature")
            category.frame = CGRect(x: 16, y: size.height - 36, width: 300, height: 26)
            picker.addSubview(category)
            host.addSubview(title)
            host.addSubview(picker)
            return host
        })
        try FrameGalleryPicture.write(bitmap, named: "picker-below-toolbar")

        // Assert
        #expect(frame.maxY == 432)
        #expect(bitmap.colorAt(x: 1100, y: 88)?.alphaComponent == 0)
        #expect(bitmap.colorAt(x: 1100, y: 124)?.alphaComponent == 1)
    }
}
