package import AppKit

/// The selected recent search's cross: an image that VoiceOver presses as a button; a click reaches it through its row,
/// which takes no first click.
package final class SearchSuggestionRemoveButton: NSImageView {
    /// Called when pressed.
    package var pressed: () -> Void = {}

    /// The first click that only brings Fabric forward removes nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// A click is its row's, which removes the recent search.
    override package func mouseDown(with event: NSEvent) {
        pressed()
    }

    /// A press removes the recent search.
    override package func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }
}
