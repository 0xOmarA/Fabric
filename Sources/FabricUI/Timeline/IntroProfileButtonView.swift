package import AppKit

/// The direct conversation intro's View Profile button (DESIGN C39, Slack's outlined button in `owner/02`): the row draws
/// its 1 pt `controlEdge` outline and its title, and this borderless button over them takes the click, VoiceOver and the
/// keyboard, and draws the states Slack's button has: hovered, it fills inside the outline with `tileFill`; pressed, the
/// fill darkens to twice that; with keyboard focus, the system focus ring follows the outline's 8 pt corners. Its fills
/// are translucent, so the title under them reads through.
package final class IntroProfileButtonView: KeyStopButton {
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

    /// The pointer entered: the hover fill shows.
    package override func mouseEntered(with event: NSEvent) {
        setHovering(true)
    }

    /// The pointer left: the hover fill goes.
    package override func mouseExited(with event: NSEvent) {
        setHovering(false)
    }

    /// Shows or hides the hover fill (the row also clears it when it is reused).
    package func setHovering(_ hovering: Bool) {
        guard hovering != self.hovering else {
            return
        }
        self.hovering = hovering
        needsDisplay = true
    }
}
