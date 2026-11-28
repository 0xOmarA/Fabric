public import AppKit

/// A split view divider's keyboard stop: a splitter for VoiceOver, named by the host, that takes the keyboard while it
/// shows and draws its focus ring inside its gutter, while every press and drag still reaches the split view under it.
/// The host decides what a key does there (Tab leaving it for the window's next region).
///
/// ```swift
/// let stop = SplitDividerFocusStop(label: "Sidebar divider")
/// stop.keyHandler = { event in event.keyCode == 48 }
/// ```
open class SplitDividerFocusStop: NSView {
    /// Handles a key pressed while the stop has the keyboard; true when handled.
    public var keyHandler: (NSEvent) -> Bool = { _ in false }
    /// The split view the stop belongs to for Accessibility, as AppKit's own splitters do: drawn on the window's field
    /// over the split's edge, it is read inside the split group, never as a sibling lying over it (K7).
    public weak var accessibilityHost: NSView?

    /// A stop named `label` for VoiceOver.
    public init(label: String) {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(label)
        focusRingType = .exterior
    }

    /// Stops are built in code.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The part of the stop Accessibility reads, in its own coordinates: the gap between the panes it divides, so it
    /// lies over neither (K7); nil reads the whole stop.
    public var accessibilityBand: NSRect?

    /// The band's place on the screen, else the whole stop's.
    override open func accessibilityFrame() -> NSRect {
        guard let accessibilityBand else {
            return super.accessibilityFrame()
        }
        let whole = super.accessibilityFrame()
        let y = isFlipped ? whole.maxY - accessibilityBand.maxY : whole.minY + accessibilityBand.minY
        return NSRect(x: whole.minX + accessibilityBand.minX, y: y, width: accessibilityBand.width, height: accessibilityBand.height)
    }

    /// The split view the stop belongs to, else its superview.
    override open func accessibilityParent() -> Any? {
        accessibilityHost ?? super.accessibilityParent()
    }

    /// The divider takes the keyboard while it shows.
    override open var acceptsFirstResponder: Bool {
        !isHiddenOrHasHiddenAncestor
    }

    /// The split view still receives every press and drag.
    override open func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The host's key handling first, then the responder chain.
    override open func keyDown(with event: NSEvent) {
        if keyHandler(event) {
            return
        }
        super.keyDown(with: event)
    }

    /// The focus ring is inset so it stays in the divider's gutter.
    override open var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 1, dy: 1)
    }

    /// The focus ring's rounded shape.
    override open func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 2, yRadius: 2).fill()
    }

    /// The focus ring shows when the keyboard arrives.
    override open func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        noteFocusRingMaskChanged()
        return accepted
    }

    /// The focus ring goes when the keyboard leaves.
    override open func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        noteFocusRingMaskChanged()
        return accepted
    }
}
