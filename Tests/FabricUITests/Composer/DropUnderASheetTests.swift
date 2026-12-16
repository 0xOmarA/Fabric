import AppKit
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Testing

/// Files dragged over a conversation while a sheet covers its window (L8, the lead's decision of 2026-11-17): the drop is
/// refused, with no highlight and no chip, since the person can neither see nor act on the message box under the sheet;
/// before, it quietly became a chip behind the sheet. With the sheet gone, the same drag attaches.
@MainActor
@Suite(.scratchDirectory)
struct DropUnderASheetTests {
    /// A window whose sheet is attached as AppKit attaches one, without showing anything.
    final class SheetedWindow: NSWindow {
        /// The sheet, while one is attached.
        var covering: NSWindow?
        /// The attached sheet.
        override var attachedSheet: NSWindow? { covering }
    }

    /// Under a sheet the drag is not taken and nothing shows; without it the files become chips.
    @Test func filesDroppedUnderASheetAreRefused() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let (card, _) = ConversationDropTests.card(fixture)
        let window = SheetedWindow(contentRect: card.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = card
        window.covering = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let drag = ScriptedDrag(files: [try ConversationDropTests.file("a.txt")])
        defer { drag.release() }

        // Act
        let entered = card.draggingEntered(drag)
        let shown = !card.dropHighlight.isHidden
        let taken = card.performDragOperation(drag)
        let chipsUnder = fixture.controller.attachments.count
        card.draggingExited(drag)
        window.covering = nil
        let takenAfter = card.performDragOperation(drag)

        // Assert
        #expect(entered == [])
        #expect(!shown)
        #expect(!taken)
        #expect(chipsUnder == 0)
        #expect(takenAfter)
        #expect(fixture.controller.attachments.count == 1)
    }
}
