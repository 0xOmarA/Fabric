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
    /// Whether the caret points toward the name (a collapsed section).
    package var pointsAhead = false {
        didSet { needsDisplay = true }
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
        let path = NSBezierPath()
        if pointsAhead {
            let ahead: CGFloat = userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
            path.move(to: NSPoint(x: mid.x - ahead * depth / 2, y: mid.y - half))
            path.line(to: NSPoint(x: mid.x + ahead * depth / 2, y: mid.y))
            path.line(to: NSPoint(x: mid.x - ahead * depth / 2, y: mid.y + half))
        } else {
            path.move(to: NSPoint(x: mid.x - half, y: mid.y - depth / 2))
            path.line(to: NSPoint(x: mid.x + half, y: mid.y - depth / 2))
            path.line(to: NSPoint(x: mid.x, y: mid.y + depth / 2))
        }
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
