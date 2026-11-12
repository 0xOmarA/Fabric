import AppKit
import FabricUI
import Testing

/// A message set through Accessibility, as Voice Control, a switch-control keyboard or the acceptance runner sets it.
@MainActor
struct ComposerAccessibilityValueTests {
    /// The value replaces the message as typed text: the storage holds it and the controller hears of it once, so Send
    /// sends it. AppKit's own text view put the text in the storage without a change the composer heard.
    @Test func valueSetThroughAccessibilityIsTypedText() {
        // Arrange
        let harness = ComposerHarness()
        harness.type("old draft")
        let before = harness.actions.commits

        // Act
        harness.view.setAccessibilityValue("composer check")
        harness.endEvent()

        // Assert
        #expect(harness.view.string == "composer check")
        #expect(harness.actions.commits == before + 1)
    }
}
