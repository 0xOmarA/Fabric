package import AppKit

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
    /// The stronger inside edge while the control is held.
    private static let pressedEdge: CGFloat = 2
    /// An in-flight reaction is dimmed while it waits for the server.
    private static let pendingAlpha: CGFloat = 0.6

    /// Draws the C49 capsule and labels in the flipped coordinate system of their measured pill.
    package static func draw(
        _ pill: ReactionLayout.Pill, in bounds: CGRect, palette: ReactionPillPalette,
        hoveredOwn: Bool, pending: Bool, pressed: Bool = false
    ) {
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        defer { context?.restoreGState() }
        context?.setAlpha(pending ? pendingAlpha : 1)
        let shape = capsule(in: bounds, inset: pressed ? pressedEdge / 2 : edgeInset)
        palette.fill.setFill()
        shape.fill()
        palette.edge.setStroke()
        shape.lineWidth = pressed ? pressedEdge : (hoveredOwn ? hoveredOwnEdge : edge)
        shape.stroke()
        drawKey(of: pill, ink: palette.count)
        let count = NSAttributedString(string: pill.label.count, attributes: [.font: pill.countFont, .foregroundColor: palette.count])
        count.draw(at: pill.countOrigin)
    }

    /// Paints the normal emoji at its native advance and ellipsizes a long key in its measured slot.
    private static func drawKey(of pill: ReactionLayout.Pill, ink: NSColor) {
        if let clip = pill.emojiClip {
            guard clip.width > 0 else { return }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            NSAttributedString(string: pill.label.emoji, attributes: [.font: pill.emojiFont, .foregroundColor: ink, .paragraphStyle: paragraph])
                .draw(with: clip, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            NSAttributedString(string: pill.label.emoji, attributes: [.font: pill.emojiFont, .foregroundColor: ink]).draw(at: pill.emojiOrigin)
        }
    }

    /// Draws the same capsule around the Add Reaction control's native symbol.
    package static func drawAddBackground(in bounds: CGRect, fill: NSColor) {
        fill.setFill()
        capsule(in: bounds).fill()
    }

    /// The boundary inset by half the standard stroke.
    private static func capsule(in bounds: CGRect, inset: CGFloat = edgeInset) -> NSBezierPath {
        let radius = max(bounds.height / 2 - inset, 0)
        return NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
    }
}

/// The passive face shared by an ordinary, selected, or pending reaction (DESIGN C49).
/// Its host owns the native control, capability and accessible action that govern the same measured capsule.
package final class ReactionPillView: NSView {
    /// The capsule and label positions assigned by its strip.
    private var geometry: ReactionLayout.Pill?
    /// Whether this account owns a reaction to this message.
    private let selected: Bool
    /// Whether its reaction change is still in flight.
    private let pending: Bool
    /// Resolves the capsule's colours for the current hover state and appearance.
    private let palette: (Bool) -> ReactionPillPalette
    /// The hover flag supplied by the host's pointer observer.
    package var hovered = false {
        didSet {
            if hovered != oldValue {
                needsDisplay = true
            }
        }
    }

    /// The host's enabled pointer press while it stays inside the capsule.
    package var pressed = false {
        didSet {
            if pressed != oldValue {
                needsDisplay = true
            }
        }
    }

    /// Creates the face independently of the host's input handling.
    package init(selected: Bool, pending: Bool, palette: @escaping (Bool) -> ReactionPillPalette) {
        self.selected = selected
        self.pending = pending
        self.palette = palette
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// The capsule is assembled in code.
    package required init?(coder: NSCoder) { nil }

    /// Label positions are measured from the capsule's top.
    package override var isFlipped: Bool { true }

    /// The enclosing control takes the click for the whole measured capsule.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Uses the label positions already measured by the strip.
    package func show(_ geometry: ReactionLayout.Pill) {
        guard self.geometry != geometry else { return }
        self.geometry = geometry
        needsDisplay = true
    }

    /// Paints the measured capsule for the current state.
    package override func draw(_ dirtyRect: NSRect) {
        guard let geometry else { return }
        ReactionPillFace.draw(
            geometry, in: bounds, palette: palette(hovered || pressed),
            hoveredOwn: selected && hovered, pending: pending, pressed: pressed)
    }

    /// Uses the current appearance's palette when the capsule next draws.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
