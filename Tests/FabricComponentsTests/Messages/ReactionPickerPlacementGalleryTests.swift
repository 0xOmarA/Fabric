import AppKit
import FabricComponents
import Testing

/// The picker keeps its whole category strip below the search band even at the shortest window height.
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
}
