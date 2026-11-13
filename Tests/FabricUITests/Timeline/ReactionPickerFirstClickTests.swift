import AppKit
import FabricUI
import Testing

/// The reaction picker answers the first click from another app (owner, 2026-11-13: a person arriving from another
/// app had to click an emoji twice): its emoji grid, its category strip and its search field each take it, as the
/// message box and the sidebar rows take theirs.
@MainActor
struct ReactionPickerFirstClickTests {
    /// The grid, the card with its strip and the search field accept the first mouse.
    @Test func theGridTheStripAndTheSearchTakeTheFirstClick() {
        // Arrange
        let view = EmojiPickerView(frequentlyUsed: ["👍"])
        let click = NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)

        // Act
        let taken = [view.grid.acceptsFirstMouse(for: click), view.acceptsFirstMouse(for: click), view.searchField.acceptsFirstMouse(for: click)]

        // Assert
        #expect(taken == [true, true, true])
    }
}
