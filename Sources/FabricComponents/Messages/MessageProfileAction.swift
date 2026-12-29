public import AppKit

/// The View Profile action adds native press, hover and focus feedback over the portrait and text.
open class MessageProfileAction: ActionButtonView {
    /// The native action's visible state.
    package enum Look: Sendable, Equatable {
        /// Leaves the underlying label clear.
        case resting
        /// Highlights the participant.
        case hovered
        /// Deepens the highlight while the native button tracks a press.
        case pressed
    }

    /// The hover and keyboard focus shape.
    package static let cornerRadius: CGFloat = 8
    /// Resolves the translucent input feedback in the effective appearance.
    private let fill: () -> NSColor
    /// Whether the pointer can reach the action.
    private var hovering = false

    /// Puts an AppKit action over the label drawn by the message row.
    package init(frame: CGRect, fill: @escaping () -> NSColor) {
        self.fill = fill
        super.init(frame: frame)
        isBordered = false
        title = ""
        focusRingType = .exterior
        setButtonType(.momentaryChange)
    }

    /// Profile actions are installed in code.
    public required init?(coder: NSCoder) { nil }

    /// The native press has precedence over hover.
    package final var look: Look {
        if isHighlighted { return .pressed }
        return hovering ? .hovered : .resting
    }

    /// Updates the face when pointer routing changes.
    @discardableResult
    package final func showHover(_ hovering: Bool) -> Bool {
        guard hovering != self.hovering else { return false }
        self.hovering = hovering
        needsDisplay = true
        return true
    }

    /// Keeps the pressed face in step with native tracking.
    override public final var isHighlighted: Bool {
        didSet {
            if isHighlighted != oldValue {
                needsDisplay = true
            }
        }
    }

    /// The whole identity responds to a hover or a press.
    override public final func draw(_ dirtyRect: NSRect) {
        let look = look
        guard look != .resting else { return }
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        fill().setFill()
        shape.fill()
        if look == .pressed { shape.fill() }
    }

    /// Keyboard focus follows the same shape.
    override public final func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).fill()
    }

    /// The native focus ring uses the complete action bounds.
    override public final var focusRingMaskBounds: NSRect { bounds }
}
