package import AppKit

/// The selected recent search's cross: its 12 pt `xmark` centred in a round target that is all of its frame, so no
/// invisible rim around the mark removes anything (B-14). While the pointer is over the target a round fill shows its
/// whole extent; a press removes the recent search only on its release inside the target, so a press dragged away
/// removes nothing. VoiceOver presses it as a button.
package final class SearchSuggestionRemoveButton: NSImageView {
    /// Called when pressed.
    package var pressed: () -> Void = {}
    /// The fill the target shows while the pointer is over it, and darker while pressed.
    package var hoverFill: NSColor = .clear {
        didSet { needsDisplay = true }
    }
    /// Whether the pointer is over the target.
    package private(set) var hovered = false {
        didSet { needsDisplay = true }
    }
    /// Whether a press began on the target and has not been released.
    package private(set) var held = false {
        didSet { needsDisplay = true }
    }
    /// The tracking of the pointer over the target.
    private var tracking: NSTrackingArea?

    /// A cross drawn at its symbol's own size in the middle of its target.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        imageScaling = .scaleNone
        imageAlignment = .alignCenter
    }

    /// Crosses are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The first click that only brings Fabric forward removes nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// A press holds the target; nothing is removed yet.
    override package func mouseDown(with event: NSEvent) {
        held = true
    }

    /// A release inside the target removes the recent search; one outside it removes nothing.
    override package func mouseUp(with event: NSEvent) {
        let inside = isTarget(convert(event.locationInWindow, from: nil))
        let wasHeld = held
        held = false
        if wasHeld && inside {
            pressed()
        }
    }

    /// Whether `point`, in the cross's coordinates, lies on its round target.
    package func isTarget(_ point: CGPoint) -> Bool {
        let radius = min(bounds.width, bounds.height) / 2
        return hypot(point.x - bounds.midX, point.y - bounds.midY) <= radius
    }

    /// A press removes the recent search.
    override package func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }

    /// The pointer came over the target.
    override package func mouseEntered(with event: NSEvent) {
        hovered = true
    }

    /// The pointer left the target.
    override package func mouseExited(with event: NSEvent) {
        hovered = false
    }

    /// Tracks the pointer over the whole frame.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// A hidden cross is neither hovered nor held.
    override package var isHidden: Bool {
        didSet {
            if isHidden {
                hovered = false
                held = false
            }
        }
    }

    /// The round fill while hovered or held, then the mark.
    override package func draw(_ dirtyRect: NSRect) {
        if hovered || held {
            let fill = held ? hoverFill.withAlphaComponent(min(hoverFill.alphaComponent * 2, 1)) : hoverFill
            fill.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
        super.draw(dirtyRect)
    }
}
