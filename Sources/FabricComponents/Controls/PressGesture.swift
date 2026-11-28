package import AppKit

/// One press of a control, the one rule every control of the app follows (DECISIONS rule 6, B-129): the pressed look
/// on pointer-down inside the control, kept while the pointer stays inside, gone for good once a drag leaves it (the
/// press is cancelled even if the pointer comes back, as B-18 decided), and the action only on a release inside a press
/// that was never cancelled. The keyboard and VoiceOver act through `perform()`: one action, with no pressed look.
///
/// The view forwards its own mouse events, so no event loop of the press's own blocks the window:
///
/// ```swift
/// private lazy var press = PressGesture(face: { [weak self] _ in self?.needsDisplay = true }) { [weak self] in self?.toggle() }
/// override func mouseDown(with event: NSEvent) { press.mouseDown(event, in: self, enabled: isEnabled) }
/// override func mouseDragged(with event: NSEvent) { press.mouseDragged(event, in: self) }
/// override func mouseUp(with event: NSEvent) { press.mouseUp(event, in: self) }
/// override func accessibilityPerformPress() -> Bool { press.perform(); return true }
/// ```
@MainActor
package final class PressGesture {
    /// Whether the control shows its pressed look now.
    package private(set) var isPressed = false
    /// The press under way, if one began inside.
    private var click = ClickRelease()
    /// Shows or takes away the pressed look.
    private let face: @MainActor (Bool) -> Void
    /// What a completed press does.
    private let action: @MainActor () -> Void

    /// A press whose look `face` shows and whose completion runs `action`.
    package init(face: @escaping @MainActor (Bool) -> Void = { _ in }, action: @escaping @MainActor () -> Void) {
        self.face = face
        self.action = action
    }

    /// The pointer went down, inside the control or not; an enabled press inside shows the pressed look.
    package func down(inside: Bool) {
        click.press(inside: inside)
        show(click.pressed)
    }

    /// The pointer moved while down: leaving the control cancels the press for good.
    package func drag(inside: Bool) {
        guard click.pressed, !inside else {
            return
        }
        click.press(inside: false)
        show(false)
    }

    /// The pointer went up: the action runs once when the press was never cancelled and ends inside.
    package func up(inside: Bool) {
        let completes = click.release(inside: inside)
        show(false)
        if completes {
            action()
        }
    }

    /// Drops a press under way with no action, as when the control is disabled or hidden mid-press.
    package func cancel() {
        _ = click.release(inside: false)
        show(false)
    }

    /// The keyboard's or VoiceOver's press: the action at once, with no pressed look.
    package func perform() {
        action()
    }

    /// Forwards `view`'s pointer-down; a disabled control takes no press.
    package func mouseDown(_ event: NSEvent, in view: NSView, enabled: Bool = true) {
        down(inside: enabled && Self.isInside(event, view))
    }

    /// Forwards `view`'s drag.
    package func mouseDragged(_ event: NSEvent, in view: NSView) {
        drag(inside: Self.isInside(event, view))
    }

    /// Forwards `view`'s pointer-up.
    package func mouseUp(_ event: NSEvent, in view: NSView) {
        up(inside: Self.isInside(event, view))
    }

    /// Whether `event` happened over `view`'s bounds.
    private static func isInside(_ event: NSEvent, _ view: NSView) -> Bool {
        view.bounds.contains(view.convert(event.locationInWindow, from: nil))
    }

    /// Updates the look when it changes.
    private func show(_ pressed: Bool) {
        guard pressed != isPressed else {
            return
        }
        isPressed = pressed
        face(pressed)
    }
}
