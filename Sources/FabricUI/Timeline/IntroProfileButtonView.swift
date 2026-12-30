package import AppKit
package import FabricComponents

/// Supplies the conversation's window and pointer routing to the shared View Profile action.
package final class IntroProfileButtonView: MessageProfileAction, PointerFollowing {
    /// The pointing hand where the window can deliver an activation.
    private let pointerHand = PointerHand()

    /// The hover tracking area.
    private var tracking: NSTrackingArea?

    /// A borderless action whose frame and target belong to the transcript row.
    package init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect) { FabricColor.color(.tileFill) }
        KeyStopButton.installShellInput(on: self, pointerHand: pointerHand)
    }

    /// Profile actions are installed in code.
    package required init?(coder: NSCoder) { nil }

    /// Tracks the pointer for the hover fill.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer entered: the hover fill shows where a click would reach the button.
    package override func mouseEntered(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    package override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if ListPointerLight.lit !== self { pointerIsAt(event.locationInWindow) }
    }

    /// Joined or left a window: only a part in a window can be under the pointer, and one taken out (its row scrolled
    /// off and set aside for reuse) gets no exit, so its look goes now (`ListPointerLight`).
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ListPointerLight.part(self, isShown: FormKit.window(of: self) != nil)
    }

    /// The pointer left: the hover fill goes.
    package override func mouseExited(with event: NSEvent) {
        pointerIsAt(nil)
    }

    /// The pointer is at `point` (window coordinates), or off the button, from its own tracking or after the rows moved
    /// under a still pointer (`ListPointerLight`): the fill shows only where the point lies on the button and a click
    /// there would reach it. `hit` is the window's hit at `point` when the caller has it.
    package func pointerIsAt(_ point: CGPoint?, hit: WindowHit? = nil) {
        setHovering(receivesHover(at: point, given: hit))
    }

    /// Shows or hides the hover fill (the row also clears it when it is reused).
    package func setHovering(_ hovering: Bool) {
        guard showHover(hovering) else { return }
        if hovering {
            ListPointerLight.didLight(self)
        } else {
            ListPointerLight.didDim(self)
        }
    }
}
