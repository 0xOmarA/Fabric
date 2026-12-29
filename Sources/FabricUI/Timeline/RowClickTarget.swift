package import AppKit
package import FabricComponents

/// The pointer and the click of a part a row draws that a click acts on (a reply's context and quote, the replies bar, a
/// picture or a file): the pointing hand where a click would reach the part (`receivesClick(at:)`, so never under the
/// hover bar or a card lying over it), the arrow elsewhere, and the action on the release of a press that began on the
/// part, over the part, so a press dragged off cancels as a button's does (Slack's are buttons). It owns the part's one
/// cursor tracking area; the part hands it its mouse-down and mouse-up.
///
/// ```swift
/// let click = RowClickTarget()
/// click.attach(to: self)                                  // from init
/// click.install(on: self)                                 // from updateTrackingAreas
/// override func mouseDown(with event: NSEvent) { click.press(event, in: self) }
/// override func mouseUp(with event: NSEvent) { click.release(event, in: self, perform: onActivate) }
/// ```
@MainActor
package final class RowClickTarget: NSResponder, MessageTargetTracking {
    /// The shape shown, through the system cursor or a test's recorder.
    package let cursor = PointerCursor()
    /// Whether a click acts on the part now; the hand shows only while it does.
    package var acts: () -> Bool = { true }
    /// The part tracked.
    private weak var view: NSView?
    /// The cursor tracking area installed.
    private var area: NSTrackingArea?
    /// Whether a press began on the part and has not been released.
    private var click = ClickRelease()
    /// Whether the target is tracking a press.
    var pressed: Bool { click.pressed }

    /// A target that tracks nothing yet.
    override package init() {
        super.init()
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Makes `view` the part the target decides for, before AppKit first asks it for its tracking areas.
    package func attach(to view: NSView) {
        self.view = view
    }

    /// Installs the cursor area on `view` over its visible bounds, in place of the one installed before.
    package func install(on view: NSView) {
        if let area, let previous = self.view {
            previous.removeTrackingArea(area)
        }
        self.view = view
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        view.addTrackingArea(area)
        self.area = area
    }

    /// The shape for the pointer at `point` (window coordinates): the hand where a click acting on the part reaches it.
    package func shape(at point: CGPoint) -> PointerShape {
        guard let view, acts(), view.receivesClick(at: point) else {
            return .arrow
        }
        return .pointingHand
    }

    /// The file plate and the cursor must agree about which action is reachable.
    private func follow(_ point: CGPoint) {
        let shape = shape(at: point)
        cursor.follow(shape)
        (view as? MessageOverlayTarget)?.showCardFace(shape == .pointingHand ? .hovered : .rest)
    }

    func cancel() {
        click = ClickRelease()
        (view as? MessageOverlayTarget)?.showCardFace(.rest)
    }

    /// The pointer came over the part.
    override package func cursorUpdate(with event: NSEvent) {
        follow(event.locationInWindow)
    }

    /// The pointer moved over the part, onto or off a piece something else covers.
    override package func mouseMoved(with event: NSEvent) {
        follow(event.locationInWindow)
    }

    /// The pointer left the part: a hand it set goes back to the arrow.
    override package func mouseExited(with event: NSEvent) {
        cursor.leave()
        (view as? MessageOverlayTarget)?.showCardFace(.rest)
    }

    /// A press on `view`: remembered, so its release acts.
    package func press(_ event: NSEvent, in view: NSView) {
        click.press(inside: acts())
    }

    /// The release of a press on `view`: `perform` runs when the press began on it and the release is over it.
    package func release(_ event: NSEvent, in view: NSView, perform: () -> Void) {
        let inside = acts() && view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        guard click.release(inside: inside) else {
            return
        }
        perform()
    }
}
