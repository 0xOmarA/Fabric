import AppKit
import FabricStrings
import FabricUI
import Testing

/// The control that closes a conversation shown beside search.
@MainActor
struct SearchBesideCloseTests {
    /// The dismiss control uses the same visible symbol as the thread header and names its destination action.
    @Test func sharedHeaderButtonClosesTheConversation() {
        // Arrange
        let header = ConversationHeaderView()
        header.showsClose = true
        var closed = 0
        header.onClose = { closed += 1 }

        // Act
        header.closeControl.performClick(nil)

        // Assert
        #expect(header.closeControl.image != nil)
        #expect(!header.closeControl.isBordered)
        #expect(header.closeControl.accessibilityLabel() == L10n.searchCloseConversation())
        #expect(header.closeControl.toolTip == L10n.searchCloseConversation())
        #expect(closed == 1)
    }
}
