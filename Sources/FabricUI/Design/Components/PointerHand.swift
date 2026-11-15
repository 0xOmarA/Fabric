package import AppKit

/// The pointing hand over a control a click acts on, or a plain view a click acts on (the lead's rule of 2026-11-13: a
/// hand over everything a click acts on, the I-beam over text you can type in, the arrow elsewhere). It owns the view's
/// one cursor tracking area: on each cursor update the view shows the hand while it acts (a control while it is enabled)
/// and a click at the pointer would reach it
/// (`receivesClick(at:)`, so never under a scrim, a card or a bar lying over it), the arrow otherwise, and on exit a hand
/// it set goes back to the arrow. The shape goes through `PointerCursor`, so a test reads it and never sets the real one.
///
/// ```swift
/// final class StarButton: NSButton {
///     let hand = PointerHand()
///     override init(frame: NSRect) { super.init(frame: frame); hand.install(on: self) }
/// }
/// ```
@MainActor
package final class PointerHand: NSResponder {
    /// The shape shown, through the system cursor or a test's recorder.
    package let cursor = PointerCursor()
    /// The view tracked.
    private weak var view: NSView?
    /// Whether the view acts on a click now: a control's `isEnabled`, or what a plain view says.
    private var acts: @MainActor () -> Bool = { false }
    /// The tracking area installed.
    private var area: NSTrackingArea?

    /// A hand that tracks nothing yet.
    override package init() {
        super.init()
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Installs the cursor area on `control` over its visible bounds, in place of the one installed before.
    package func install(on control: NSControl) {
        install(on: control) { [weak control] in control?.isEnabled ?? false }
    }

    /// Installs the cursor area on `view`, a plain view a click acts on (a choice row whose words press its mark), over
    /// its visible bounds, in place of the one installed before; the hand shows while `acts` says a click acts.
    package func install(on view: NSView, acts: @escaping @MainActor () -> Bool) {
        if let area, let previous = self.view {
            previous.removeTrackingArea(area)
        }
        self.view = view
        self.acts = acts
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .inVisibleRect, .activeAlways], owner: self)
        view.addTrackingArea(area)
        self.area = area
    }

    /// The shape at `point` (window coordinates): the hand where the view acts and would take a click there.
    package func shape(at point: CGPoint) -> PointerShape {
        guard let view, acts(), view.receivesClick(at: point) else {
            return .arrow
        }
        return .pointingHand
    }

    /// The pointer came over the control: its shape follows.
    override package func cursorUpdate(with event: NSEvent) {
        cursor.follow(shape(at: event.locationInWindow))
    }

    /// The pointer left the control: a hand it set goes back to the arrow.
    override package func mouseExited(with event: NSEvent) {
        cursor.leave()
    }
}
