package import AppKit

/// A view that does one thing when it is clicked and the same thing when an assistive application presses it
/// (VoiceOver's VO-Space, Voice Control's "click", Switch Control, any Accessibility client by process id): a part a
/// person operates that is no control, such as a photo tile, so it is never operable by the mouse alone (DESIGN.md
/// 3.32.4).
///
/// ```swift
/// let tile = PressableView()
/// tile.onPress = { open(photo) }
/// tile.setAccessibilityLabel("Photo from Alice")
/// ```
package class PressableView: NSView {
    /// What a click or a press does.
    package var onPress: () -> Void = {}

    /// A click does it.
    override package func mouseDown(with event: NSEvent) {
        onPress()
    }

    /// An Accessibility press does what a click does.
    override package func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }
}
