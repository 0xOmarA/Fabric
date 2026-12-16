import AppKit
import FabricUI
import Testing

/// Offscreen popups still process input without ordering a real window.
@MainActor
struct SurfacePresentationTests {
    /// The autocomplete popup shown off screen is recorded with its suggestions and never ordered; Escape records it
    /// hidden.
    @Test func autocompletePopupShownOffscreenIsRecordedAndNeverOrdered() async {
        // Arrange
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice", "Alfred", "Bob"]))
        fixture.type("@al")
        await fixture.controller.autocompleteSettled()

        // Act
        let recordedShown = fixture.surfaces.isVisible(.autocompletePopup)
        let ordered = fixture.controller.autocompletePanel.isVisible
        let shown = fixture.controller.suggestions.map(\.title)
        fixture.controller.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        // Assert
        #expect(recordedShown)
        #expect(ordered == false)
        #expect(shown == ["Alice", "Alfred"])
        #expect(fixture.surfaces.isVisible(.autocompletePopup) == false)
        #expect(fixture.surfaces.events.last == .hidden(.autocompletePopup))
        #expect(fixture.controller.autocompletePanel.isVisible == false)
    }
}
