package import AppKit
package import FabricCore

/// The click target over a message's sender: their picture, or their name (DESIGN.md 3.13.3, Slack's message
/// header). A click on it opens the sender's profile card where it was clicked, as a pill of them does; the pointer
/// shows the pointing hand over it where a click would reach it (`PointerCursor`), and the name is underlined while
/// the pointer is on it now (`ListPointerLight`: one lit part in the window, decided again after every scroll). It draws nothing else: the row draws the picture and the name under it. It takes its own
/// mouse-down, and the first click of a window that is not key; a plain view (the picture's, the drawn name) passes
/// the click up to the row and the table, which selects the row. Assistive applications reach the same through the
/// message's Show Profile action, so this view is no accessibility element.
package final class SenderTargetView: NSView, PointerFollowing {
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
    /// Whether the name shows its underline: the pointer is on it now where a click would reach it.
    package private(set) var isHovered = false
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
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Framed from the top, as the row is.
    package override var isFlipped: Bool {
        true
    }

    /// The pointer is at `point` (window coordinates), or off the name: the name is underlined only while the point
    /// lies on it and a click there would reach it, and lighting it drops the look of any other part lit in the window
    /// (`ListPointerLight`). A picture target shows no underline and never lights. `hit` is the window's hit at `point`
    /// when the caller has it.
    package func pointerIsAt(_ point: CGPoint?, hit: WindowHit? = nil) {
        let lit: Bool
        if let point, sender != nil, case .name = part, !isHiddenOrHasHiddenAncestor {
            lit = bounds.contains(convert(point, from: nil)) && receivesClick(at: point, given: hit)
        } else {
            lit = false
        }
        guard lit != isHovered else {
            return
        }
        isHovered = lit
        HoverWork.lookChanges += 1
        needsDisplay = true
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

    /// The pointer came over it: the underline follows.
    package override func mouseEntered(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer moved over it.
    package override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointerCursor.follow(cursor(at: event.locationInWindow))
        pointerIsAt(event.locationInWindow)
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
        guard isHovered, case .name(let font, let colour) = part else {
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
