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

/// A part a view draws but holds no view for (a grid's cell), as an accessibility element: a button named `label`,
/// framed in its parent view, whose press does what a click on that part does. The view that lists it keeps it for as
/// long as it shows the part: an assistive application asks the element for its role, name, frame and actions after it
/// was listed, so an element made afresh for each listing is gone by then and reads as nothing.
///
/// `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass; assistive applications call it on
/// the main thread, where the press runs.
package nonisolated final class PressableElement: NSAccessibilityElement {
    /// What a press does.
    private let press: @MainActor () -> Void

    /// A button named `label` at `frame` in `parent`'s coordinates, pressed by `press`.
    @MainActor
    package init(label: String, frame: NSRect, in parent: NSView, press: @escaping @MainActor () -> Void) {
        self.press = press
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityFrameInParentSpace(frame)
        setAccessibilityParent(parent)
    }

    /// The press does what a click does.
    override package func accessibilityPerformPress() -> Bool {
        let press = press
        MainActor.assumeIsolated {
            press()
        }
        return true
    }
}
