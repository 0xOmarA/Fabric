import AppKit
import FabricComponents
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
    /// After a search, each emoji's Accessibility frame is where the grid draws it, on the screen, so a press at the
    /// frame's centre (VoiceOver's, the real-click driver's) lands on that emoji (row A16: frames read from the grid's
    /// bottom put a real click on 👍 over the section title, and nothing was chosen).
    @Test func eachEmojisFrameIsWhereTheGridDrawsItAfterASearch() throws {
        // Arrange
        let view = EmojiPickerView(frequentlyUsed: ["👍", "🎉"])
        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: 200, y: 300), size: view.fittingSize), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = view
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        let grid = view.grid

        // Act
        view.search("thumbs up")
        view.layoutSubtreeIfNeeded()
        let cells = (grid.accessibilityChildren() ?? []).compactMap { $0 as? EmojiCellElement }
        let measured = cells.map { cell -> (frame: NSRect, drawn: NSRect, found: Bool) in
            let frame = cell.accessibilityFrame()
            let drawn = window.convertToScreen(grid.convert(cell.rect, to: nil))
            let centre = grid.convert(window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY)), from: nil)
            let found = grid.emoji(at: centre)?.name == cell.accessibilityLabel()
            return (frame, drawn, found)
        }

        // Assert
        #expect(!cells.isEmpty)
        #expect(measured.allSatisfy { $0.frame == $0.drawn && $0.found }, "\(measured)")
    }
}
