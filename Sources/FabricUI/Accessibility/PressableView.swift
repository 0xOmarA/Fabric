package import AppKit
package import FabricComponents

/// A part a view draws but holds no view for (a grid's cell), as an accessibility element: a button named `label`,
/// framed where its parent view draws it now (`ViewDrawnFrame`), whose press does what a click on that part does. The
/// view that lists it keeps it for as long as it shows the part: an assistive application asks the element for its
/// role, name, frame and actions after it was listed, so an element made afresh for each listing is gone by then and
/// reads as nothing.
///
/// The frame is worked out when it is asked for, by the parent itself, which may be flipped and may scroll. A frame
/// handed over once in the parent's space was read from the parent's bottom: in the message box's emoji picker,
/// VoiceOver's outline, Voice Control's numbered overlay and an outside client's click at the frame's middle landed on
/// another emoji, while VoiceOver's own press still chose the right one.
///
/// `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass; assistive applications call it on
/// the main thread, where the press runs.
package nonisolated final class PressableElement: NSAccessibilityElement {
    /// What a press does.
    private let press: @MainActor () -> Void
    /// The part's rectangle in the parent's own coordinates.
    private let rect: NSRect
    /// The view that draws the part.
    private weak var parent: NSView?

    /// A button named `label` at `frame` in `parent`'s coordinates, pressed by `press`.
    @MainActor
    package init(label: String, frame: NSRect, in parent: NSView, press: @escaping @MainActor () -> Void) {
        self.press = press
        rect = frame
        self.parent = parent
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityParent(parent)
    }

    /// Where the parent draws the part on the screen now.
    override package func accessibilityFrame() -> NSRect {
        let parent = parent
        let rect = rect
        return MainActor.assumeIsolated {
            ViewDrawnFrame.onScreen(rect, of: parent)
        }
    }

    /// The press does what a click does.
    override package func accessibilityPerformPress() -> Bool {
        let press = press
        MainActor.assumeIsolated {
            press()
        }
        return true
    }

    /// Enabled: an element of the app's own (no view) answers false by default, which VoiceOver reads as "dimmed"
    /// around controls that work.
    override package func isAccessibilityEnabled() -> Bool {
        true
    }
}

/// The AppKit row target used by views that expose selection or actions through VoiceOver.
package final class RowPressTarget: RowAccessibilityTarget {}
