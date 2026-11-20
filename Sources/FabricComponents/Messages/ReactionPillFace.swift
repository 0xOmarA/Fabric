public import AppKit

/// The resolved C49 colours for one pill.
package struct ReactionPillPalette {
    /// The capsule fill.
    package let fill: NSColor
    /// The idle, hovered, or selected outline.
    package let edge: NSColor
    /// The count's ink.
    package let count: NSColor

    /// Uses the host's tokens for the current appearance and state.
    package init(fill: NSColor, edge: NSColor, count: NSColor) {
        self.fill = fill
        self.edge = edge
        self.count = count
    }
}

/// Paints a reaction pill at the positions returned by the reaction layout.
package enum ReactionPillFace {
    /// The inside stroke's half-width inset.
    private static let edgeInset: CGFloat = 0.5
    /// The outline while the account hovers on its own reaction.
    private static let hoveredOwnEdge: CGFloat = 1.5
    /// The outline for other visible edges.
    private static let edge: CGFloat = 1
    /// An in-flight reaction is dimmed while it waits for the server.
    private static let pendingAlpha: CGFloat = 0.6

    /// Draws the C49 capsule and labels in the flipped coordinate system of their measured pill.
    package static func draw(
        _ pill: ReactionLayout.Pill, in bounds: CGRect, palette: ReactionPillPalette,
        hoveredOwn: Bool, pending: Bool
    ) {
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        defer { context?.restoreGState() }
        context?.setAlpha(pending ? pendingAlpha : 1)
        let shape = capsule(in: bounds)
        palette.fill.setFill()
        shape.fill()
        palette.edge.setStroke()
        shape.lineWidth = hoveredOwn ? hoveredOwnEdge : edge
        shape.stroke()
        let emoji = NSAttributedString(string: pill.label.emoji, attributes: [.font: pill.emojiFont])
        let count = NSAttributedString(string: pill.label.count, attributes: [.font: pill.countFont, .foregroundColor: palette.count])
        emoji.draw(at: pill.emojiOrigin)
        count.draw(at: pill.countOrigin)
    }

    /// Draws the same capsule around the Add Reaction control's native symbol.
    package static func drawAddBackground(in bounds: CGRect, fill: NSColor) {
        fill.setFill()
        capsule(in: bounds).fill()
    }

    /// The boundary inset by half the standard stroke.
    private static func capsule(in bounds: CGRect) -> NSBezierPath {
        let radius = bounds.height / 2 - edgeInset
        return NSBezierPath(roundedRect: bounds.insetBy(dx: edgeInset, dy: edgeInset), xRadius: radius, yRadius: radius)
    }
}

/// An ordinary, selected, or pending C49 capsule. The host supplies its display facts and whether it can be pressed.
open class ReactionPillControl: NSControl {
    /// The capsule and label positions assigned by its strip.
    private var geometry: ReactionLayout.Pill?
    /// Whether this account owns a reaction to this message.
    private let selected: Bool
    /// Whether its reaction change is still in flight.
    private let pending: Bool
    /// Resolves the capsule's colours for the current hover state and appearance.
    private let palette: (Bool) -> ReactionPillPalette
    /// The host may dismiss its transient UI before the native press.
    package var beforePress: () -> Void = {}
    /// The hover flag supplied by the host's pointer or focus observer.
    package var hovered = false {
        didSet {
            if hovered != oldValue { needsDisplay = true }
        }
    }

    /// Builds a display pill or button with its accessible label and help.
    package init(label: String, help: String, selected: Bool, pending: Bool, actionable: Bool, palette: @escaping (Bool) -> ReactionPillPalette) {
        self.selected = selected
        self.pending = pending
        self.palette = palette
        super.init(frame: .zero)
        isEnabled = actionable
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(actionable ? .button : .staticText)
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
        setAccessibilitySelected(selected)
        setAccessibilityHelp(help)
    }

    /// The capsule is assembled in code.
    public required init?(coder: NSCoder) { nil }

    /// Label positions are measured from the capsule's top.
    public override var isFlipped: Bool { true }

    /// Uses the label positions already measured by the strip.
    package func showGeometry(_ geometry: ReactionLayout.Pill) {
        guard self.geometry != geometry else { return }
        self.geometry = geometry
        needsDisplay = true
    }

    /// Paints the measured capsule for this control's current state.
    public override func draw(_ dirtyRect: NSRect) {
        guard let geometry else { return }
        ReactionPillFace.draw(geometry, in: bounds, palette: palette(hovered), hoveredOwn: selected && hovered, pending: pending)
    }

    /// Uses the current appearance's palette when the capsule next draws.
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// A native click activates an enabled capsule.
    public override func mouseDown(with event: NSEvent) {
        beforePress()
        _ = accessibilityPerformPress()
    }

    /// The same enabled action is available to assistive applications.
    public override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        return sendAction(action, to: target)
    }
}
