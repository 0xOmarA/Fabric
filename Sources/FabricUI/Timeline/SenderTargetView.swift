package import AppKit
package import FabricComponents
package import FabricCore

/// The click target over a message's sender: their picture, or their name (DESIGN.md 3.13.3, Slack's message
/// header). A click on it opens the sender's profile as a pill of them does. The pointer
/// shows the pointing hand over it where a click would reach it (`PointerCursor`), and the name is underlined while
/// the pointer is on it now (`ListPointerLight`: one lit part in the window, decided again after every scroll). It draws nothing else: the row draws the picture and the name under it. It takes its own
/// mouse-down, and the first click of a window that is not key; a plain view (the picture's, the drawn name) passes
/// the click up to the row and the table, which selects the row. Assistive applications reach the same through the
/// message's Show Profile action, so this view is no accessibility element.
package final class SenderTargetView: SenderHitTargetView, PointerFollowing {
    /// The sender it opens.
    package var sender: UserId?
    /// The two sender targets in a row share one profile preview.
    private(set) weak var senderHost: NSView?

    /// Keeps the host available for tracking movement between the sender’s picture and name.
    override package func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        senderHost = newSuperview
    }
    /// Opens `sender`'s profile.
    package var onOpen: (UserId) -> Void = { _ in }
    /// The pointer came onto the sender's name or picture, or left it (nil).
    package var onRest: ((SenderTargetView, UserId?) -> Void)?
    /// The pointer's shape over it.
    package let pointerCursor = PointerCursor()
    private var cursorTracking: NSTrackingArea?
    /// Whether a press began on it, so a release on it opens the profile.
    private var pressed = false

    /// The pointer is at `point` (window coordinates), or off the name: the name is underlined only while the point
    /// lies on it and a click there would reach it, and lighting it drops the look of any other part lit in the window
    /// (`ListPointerLight`). A picture target shows no underline and never lights. `hit` is the window's hit at `point`
    /// when the caller has it.
    package func pointerIsAt(_ point: CGPoint?, hit: WindowHit? = nil) {
        follow(point, hit: hit, moved: false)
    }

    private func follow(_ point: CGPoint?, hit: WindowHit?, moved: Bool) {
        let reached = point.map { point in
            sender != nil && !isHiddenOrHasHiddenAncestor && bounds.contains(convert(point, from: nil)) && receivesClick(at: point, given: hit)
        } ?? false
        // Layout may put a different author under a stationary pointer. Keep
        // the underline accurate, but only a move onto the author asks for a card.
        if moved { pointerCursor.follow(reached ? .pointingHand : .arrow) }
        if moved || !reached { onRest?(self, reached ? sender : nil) }
        let lit = if case .name = part { reached } else { false }
        guard lit != isHovered else {
            return
        }
        showUnderline(lit)
        HoverWork.lookChanges += 1
        if lit {
            ListPointerLight.didLight(self)
        } else {
            ListPointerLight.didDim(self)
        }
    }

    /// Tracks the pointer for its hover and its shape.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTracking {
            removeTrackingArea(cursorTracking)
        }
        // Its own bounds, not its visible rect, which an unclipped view stretches over the whole row.
        let area = NSTrackingArea(rect: bounds, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        cursorTracking = area
    }

    /// The shape for the pointer at `point` (window coordinates): the pointing hand where a click would reach it.
    package func cursor(at point: CGPoint) -> PointerShape {
        sender != nil && receivesClick(at: point) ? .pointingHand : .arrow
    }

    /// The pointer came over it: its shape follows.
    package override func cursorUpdate(with event: NSEvent) {
        pointerCursor.follow(cursor(at: event.locationInWindow))
    }

    /// The pointer came over it: the underline follows.
    package override func mouseEntered(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer moved over it.
    package override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = event.locationInWindow
        follow(point, hit: windowHit(at: point), moved: true)
    }

    /// The pointer left it: the underline goes, and a hand it set goes back to the arrow.
    package override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerCursor.leave()
        pointerIsAt(nil)
    }

    /// Joined or left a window: only a part in a window can be under the pointer, and one taken out (its row scrolled
    /// off and set aside for reuse) gets no exit, so its look goes now (`ListPointerLight`).
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ListPointerLight.part(self, isShown: FormKit.window(of: self) != nil)
        if FormKit.window(of: self) == nil {
            TimelineHoverPreview.shared.discard(self)
        }
    }

    /// A press on it: it takes the click rather than the row under it.
    package override func mouseDown(with event: NSEvent) {
        pressed = true
    }

    /// A release on it after a press on it opens the sender's profile.
    package override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        guard pressed, let sender, bounds.contains(convert(event.locationInWindow, from: nil)) else {
            return
        }
        onOpen(sender)
    }

    /// A click from a window that is not key still reaches it, as a link in a message does.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

}
