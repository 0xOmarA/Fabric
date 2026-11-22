import AppKit
import FabricUI
import Testing

/// The sidebar's Filter menu opens inside the sidebar column (A115).
@MainActor
@Suite
struct FilterMenuPlacementTests {
    /// A 72 pt menu under a 26 pt button ends at the button's trailing edge and starts 46 pt before the button, 4 pt
    /// below it, in flipped and unflipped buttons alike.
    @Test func theMenuEndsAtTheButtonsTrailingEdge() {
        // Arrange
        let button = NSRect(x: 0, y: 0, width: 26, height: 24)

        // Act
        let flipped = RoomListViewController.filterMenuOrigin(button: button, menuWidth: 72, flipped: true)
        let unflipped = RoomListViewController.filterMenuOrigin(button: button, menuWidth: 72, flipped: false)

        // Assert
        #expect(flipped == NSPoint(x: -46, y: 28))
        #expect(unflipped == NSPoint(x: -46, y: -4))
        #expect(flipped.x + 72 == button.maxX)
    }
}
