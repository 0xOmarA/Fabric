import AppKit
import FabricStrings
import FabricUI
import Testing

/// The control that closes a conversation shown beside search.
@MainActor
struct SearchBesideCloseTests {
    /// The close circle is the system glass circle DESIGN.md 2.9.2 names, with no glass view of Fabric's own behind it,
    /// named "Close Conversation" for VoiceOver and its tooltip, and a click on it closes the card.
    @Test func closeCircleIsTheSystemGlassButtonAndCloses() {
        // Arrange
        let close = SearchBesideCloseView()
        var closed = 0
        close.onClose = { closed += 1 }

        // Act
        close.button.performClick(nil)

        // Assert
        #expect(close.button.bezelStyle == .glass)
        #expect(close.button.borderShape == .circle)
        #expect(close.button.controlSize == .large)
        #expect(!Self.descendants(of: close).contains { $0 is NSGlassEffectView })
        #expect(close.button.accessibilityLabel() == L10n.searchCloseConversation())
        #expect(close.button.cell?.accessibilityRole() == .button)
        #expect(close.button.toolTip == L10n.searchCloseConversation())
        #expect(closed == 1)
    }

    /// The views under `view` in tree order.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
