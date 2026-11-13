package import AppKit
package import FabricCore

/// The click target over a message's sender: their picture, or their name (DESIGN.md 3.13.3, Slack's message
/// header). A click on it opens the sender's profile card where it was clicked, as a pill of them does; the pointer
/// shows the pointing hand over it where a click would reach it (`PointerCursor`), and the name is underlined while
/// hovered (`PointerHover`). It draws nothing else: the row draws the picture and the name under it. It takes its own
/// mouse-down, and the first click of a window that is not key; a plain view (the picture's, the drawn name) passes
/// the click up to the row and the table, which selects the row. Assistive applications reach the same through the
/// message's Show Profile action, so this view is no accessibility element.
package final class SenderTargetView: NSView, PointerHoverable {
    /// Which part of the sender it covers.
    package enum Part: Sendable, Equatable {
        /// The picture: the hand, no underline.
        case picture
        /// The name: the hand and an underline under the name while hovered.
        case name(font: NSFont, colour: NSColor)
    }

    /// The part it covers.
    package var part: Part = .picture {
        didSet { needsDisplay = true }
    }
    /// The sender it opens.
    package var sender: UserId?
    /// Opens `sender`'s profile.
    package var onOpen: (UserId) -> Void = { _ in }
    /// The hover, which underlines the name.
    private let hover = PointerHover(activity: .activeInKeyWindow)
    /// The pointer's shape over it.
    package let pointerCursor = PointerCursor()
    /// The cursor's tracking area.
    private var cursorTracking: NSTrackingArea?
    /// Whether a press began on it, so a release on it opens the profile.
    private var pressed = false

    /// An empty target; the row frames it.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        hover.install(on: self)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Framed from the top, as the row is.
    package override var isFlipped: Bool {
        true
    }

    /// Whether the pointer hovers it where a click would reach it (tests read it).
    package var isHovered: Bool {
        hover.isHovered
    }

    /// The hover changed: the name's underline follows.
    package func pointerHoverChanged(_ hovered: Bool) {
        needsDisplay = true
    }

    /// Tracks the pointer for its hover and its shape.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        hover.install(on: self)
        if let cursorTracking {
            removeTrackingArea(cursorTracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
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

    /// The pointer moved over it.
    package override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointerCursor.follow(cursor(at: event.locationInWindow))
    }

    /// The pointer left it: a hand it set goes back to the arrow.
    package override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerCursor.leave()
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

    /// The name's underline while hovered, under the name's baseline (the frame's top plus the font's ascender, as the
    /// row sets the name) by the font's underline offset.
    package override func draw(_ dirtyRect: NSRect) {
        guard hover.isHovered, case .name(let font, let colour) = part else {
            return
        }
        let baseline = bounds.minY + font.ascender
        let y = (baseline - font.underlinePosition).rounded(.down) + 0.5
        colour.setStroke()
        let line = NSBezierPath()
        line.lineWidth = max(1, font.underlineThickness)
        line.move(to: CGPoint(x: bounds.minX, y: y))
        line.line(to: CGPoint(x: bounds.maxX, y: y))
        line.stroke()
    }
}
