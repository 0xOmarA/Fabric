package import AppKit

/// A one-line label that truncates in its assigned frame while the row supplies its VoiceOver text.
package final class RowLabel: NSTextField {
    /// Whether clicks pass through the label to the view below it (the list header's space name over its button).
    package var passesClicks = false

    /// The label, unless clicks pass through it.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        passesClicks ? nil : super.hitTest(point)
    }

    /// An empty label.
    package init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byTruncatingTail
        maximumNumberOfLines = 1
        cell?.truncatesLastVisibleLine = true
        setAccessibilityElement(false)
        cell?.setAccessibilityElement(false)
    }

    /// Labels are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// Slack's section caret: a filled triangle 7 pt wide and 4.5 pt deep pointing down, or the same pointing toward the
/// name for a collapsed section (right, or left in a right-to-left language), centred in a 10 pt square, in the section
/// name's colour.
package final class SectionCaretView: NSView {
    /// The square the caret is centred in.
    nonisolated package static let side: CGFloat = 10
    /// Whether the caret points toward the name (a collapsed section); setting it turns the caret at once.
    package var pointsAhead = false {
        didSet { turn = pointsAhead ? 1 : 0 }
    }
    /// How far the caret has turned from pointing down (0) to pointing toward the name (1); AppKit's animator moves it
    /// through the turn.
    @objc package dynamic var turn: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    /// Points the caret toward the name or down, turning through 90° over `duration` seconds (DESIGN §2.10's 150 ms
    /// for a person's fold, B-24); zero, as Reduce Motion asks, swaps it at once.
    package func point(ahead: Bool, turningFor duration: TimeInterval) {
        guard duration > 0 else {
            pointsAhead = ahead
            return
        }
        pointsAhead = ahead
        let target = turn
        turn = ahead ? 0 : 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().turn = target
        }
    }

    /// `turn` animates through AppKit's animator.
    package override class func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "turn" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }
    /// The direction changed: a collapsed caret points the other way.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsDisplay = true }
    }
    /// The caret's colour, the section name's; nothing is drawn before the header gives it.
    package var colour: NSColor? {
        didSet { needsDisplay = true }
    }

    /// A caret pointing down.
    package init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    package override var isFlipped: Bool {
        true
    }

    /// Clicks reach the header.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The triangle.
    package override func draw(_ dirtyRect: NSRect) {
        guard let colour else {
            return
        }
        let mid = NSPoint(x: bounds.midX, y: bounds.midY)
        let half: CGFloat = 3.5
        let depth: CGFloat = 4.5
        // The caret pointing down (y grows downward here), turned by `turn` of a quarter toward the name: to the right
        // in a left-to-right layout, to the left in a right-to-left one.
        let ahead: CGFloat = userInterfaceLayoutDirection == .rightToLeft ? 1 : -1
        let angle = ahead * min(max(turn, 0), 1) * .pi / 2
        let sine = sin(angle)
        let cosine = cos(angle)
        let shape: [NSPoint] = [NSPoint(x: -half, y: -depth / 2), NSPoint(x: half, y: -depth / 2), NSPoint(x: 0, y: depth / 2)]
        var corners: [NSPoint] = []
        for point in shape {
            corners.append(NSPoint(x: mid.x + point.x * cosine - point.y * sine, y: mid.y + point.x * sine + point.y * cosine))
        }
        let path = NSBezierPath()
        path.move(to: corners[0])
        path.line(to: corners[1])
        path.line(to: corners[2])
        path.close()
        colour.setFill()
        path.fill()
    }
}

/// A view that is one colour, drawn by its layer.
@MainActor
package final class SidebarDropLayerView: NSView {
    /// The insertion rule's thickness between rows.
    private nonisolated static let ruleThickness: CGFloat = 2

    /// The rule fits the row's horizontal inset and centres over the drop boundary.
    nonisolated package static func insertionFrame(in section: CGRect, at y: CGFloat, inset: CGFloat) -> CGRect {
        CGRect(x: section.minX + inset, y: y - ruleThickness / 2, width: max(section.width - 2 * inset, 0), height: ruleThickness)
    }

    /// The colour.
    package var fill: NSColor = .clear {
        didSet {
            layer?.backgroundColor = fill.cgColor
        }
    }

    /// A layer-backed view.
    package init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Never takes the pointer: the rows under it stay the drop's and the click's.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Not an element for VoiceOver: the drop look is decoration.
    package override func isAccessibilityElement() -> Bool {
        false
    }
}
