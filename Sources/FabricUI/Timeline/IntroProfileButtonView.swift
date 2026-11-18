package import AppKit

/// The direct conversation intro's View Profile button (DESIGN C39, Slack's outlined button in `owner/02`): the row draws
/// its 1 pt `controlEdge` outline and its title, and this borderless button over them takes the click, VoiceOver and the
/// keyboard, and draws the states Slack's button has: hovered, it fills inside the outline with `tileFill`; pressed, the
/// fill darkens to twice that; with keyboard focus, the system focus ring follows the outline's 8 pt corners. Its fills
/// are translucent, so the title under them reads through.
package final class IntroProfileButtonView: KeyStopButton, PointerFollowing {
    /// The fills the button draws, in order (tests read them).
    package enum Look: Sendable, Equatable {
        /// At rest: nothing over the row's outline and title.
        case resting
        /// Hovered: `tileFill` inside the outline.
        case hovered
        /// Pressed: `tileFill` twice over.
        case pressed
    }

    /// The outline's corner radius, which the fills and the focus ring follow.
    static let cornerRadius: CGFloat = 8

    /// Whether the pointer is over the button.
    private var hovering = false
    /// The hover tracking area.
    private var tracking: NSTrackingArea?

    /// A borderless, titleless button; the row sets its frame, target and action.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        title = ""
        focusRingType = .exterior
        setButtonType(.momentaryChange)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// What the button draws now: pressed while the mouse is down in it, hovered while the pointer is over it.
    package var look: Look {
        if isHighlighted {
            return .pressed
        }
        return hovering ? .hovered : .resting
    }

    /// The fills of `look`, inside the outline's 1 pt edge.
    package override func draw(_ dirtyRect: NSRect) {
        let fills =
            switch look {
            case .resting: 0
            case .hovered: 1
            case .pressed: 2
            }
        guard fills > 0 else {
            return
        }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: Self.cornerRadius - 1, yRadius: Self.cornerRadius - 1)
        FabricColor.color(.tileFill).setFill()
        for _ in 0..<fills {
            shape.fill()
        }
    }

    /// The focus ring takes the outline's shape.
    package override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).fill()
    }

    /// The focus ring's bounds: the button's.
    package override var focusRingMaskBounds: NSRect {
        bounds
    }

    /// The pressed look follows the mouse.
    package override var isHighlighted: Bool {
        didSet {
            if isHighlighted != oldValue {
                needsDisplay = true
            }
        }
    }

    /// Tracks the pointer for the hover fill.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer entered: the hover fill shows where a click would reach the button.
    package override func mouseEntered(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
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
        setHovering(point.map { bounds.contains(convert($0, from: nil)) && receivesClick(at: $0, given: hit) } ?? false)
    }

    /// Shows or hides the hover fill (the row also clears it when it is reused).
    package func setHovering(_ hovering: Bool) {
        guard hovering != self.hovering else {
            return
        }
        self.hovering = hovering
        needsDisplay = true
        if hovering {
            ListPointerLight.didLight(self)
        } else {
            ListPointerLight.didDim(self)
        }
    }
}
