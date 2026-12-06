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

    /// Draws the C49 capsule and key in the measured pill.
    fileprivate static func draw(
        _ pill: ReactionLayout.Pill, in bounds: CGRect, palette: ReactionPillPalette,
        hoveredOwn: Bool, pending: Bool, pressed: Bool = false
    ) {
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        defer { context?.restoreGState() }
        context?.setAlpha(pending ? pendingAlpha : 1)
        let shape = capsule(in: bounds, inset: pressed ? pressedEdge / 2 : edgeInset)
        palette.fill.setFill()
        // The fill reaches the pill's edge, as Slack's does, under the inside stroke.
        (pressed ? shape : capsule(in: bounds, inset: 0)).fill()
        palette.edge.setStroke()
        shape.lineWidth = pressed ? pressedEdge : (hoveredOwn ? hoveredOwnEdge : edge)
        shape.stroke()
        drawKey(of: pill, ink: palette.count)
    }

    /// Paints the count at its measured origin. Only this label moves during its roll.
    fileprivate static func drawCount(_ pill: ReactionLayout.Pill, color: NSColor, pending: Bool) {
        let context = NSGraphicsContext.current?.cgContext
        context?.saveGState()
        defer { context?.restoreGState() }
        if pending {
            context?.setAlpha(pendingAlpha)
        }
        NSAttributedString(string: pill.label.count, attributes: [.font: pill.countFont, .foregroundColor: color]).draw(at: pill.countOrigin)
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

    /// Draws the same capsule around the Add Reaction control's native symbol, with an inside ring when given one.
    package static func drawAddBackground(in bounds: CGRect, fill: NSColor, edge: NSColor? = nil) {
        let shape = capsule(in: bounds)
        fill.setFill()
        shape.fill()
        if let edge {
            edge.setStroke()
            shape.lineWidth = Self.edge
            shape.stroke()
        }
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
    private var selected: Bool
    /// Whether its reaction change is still in flight.
    private var pending: Bool
    /// Resolves the capsule's colours for the current hover state and appearance.
    private var palette: (Bool) -> ReactionPillPalette
    /// The native count layer moves independently of the capsule's outline.
    private let count = ReactionCountView(frame: .zero)
    /// A new or newly owned capsule starts at this scale.
    nonisolated package static let startScale: CGFloat = 0.9
    /// The count's starting displacement in points.
    nonisolated package static let countRise: CGFloat = 4
    /// The hover flag supplied by the host's pointer observer.
    package var hovered = false {
        didSet {
            if hovered != oldValue {
                updateCount()
                needsDisplay = true
            }
        }
    }

    /// The host's enabled pointer press while it stays inside the capsule.
    package var pressed = false {
        didSet {
            if pressed != oldValue {
                updateCount()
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
        wantsLayer = true
        count.wantsLayer = true
        count.setAccessibilityElement(false)
        addSubview(count)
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
        count.frame = bounds
        guard self.geometry != geometry else { return }
        self.geometry = geometry
        updateCount()
        needsDisplay = true
    }

    /// Updates an existing capsule without replacing its native control.
    package func showState(selected: Bool, pending: Bool, palette: @escaping (Bool) -> ReactionPillPalette) {
        guard selected != self.selected || pending != self.pending else { return }
        self.selected = selected
        self.pending = pending
        self.palette = palette
        updateCount()
        needsDisplay = true
    }

    /// Begins after the row placed the resting frame so the transform never changes its hit target or height.
    package func animateChange(seconds: TimeInterval, reduceMotion: Bool) {
        clearAnimation()
        if reduceMotion {
            animate(layer, key: "opacity", from: 0, to: 1, seconds: seconds)
        } else {
            animate(layer, key: "transform.scale", from: Self.startScale, to: 1, seconds: seconds)
            animate(count.layer, key: "transform.translation.y", from: Self.countRise, to: 0, seconds: seconds)
        }
    }

    /// Clears the animation when a pill, row or room leaves the transcript.
    package func clearAnimation() {
        layer?.removeAnimation(forKey: "opacity")
        layer?.removeAnimation(forKey: "transform.scale")
        count.layer?.removeAnimation(forKey: "transform.translation.y")
    }

    /// Animated positions for the gallery and real-row tests.
    package var countAnimation: CAAnimation? { count.layer?.animation(forKey: "transform.translation.y") }

    /// Sets a presentation-only animation without changing the layer’s model value.
    private func animate(_ layer: CALayer?, key: String, from: CGFloat, to: CGFloat, seconds: TimeInterval) {
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = seconds
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ReachableHover.holdFirstFrame(animation)
        layer?.add(animation, forKey: key)
    }

    /// The count uses the same measured frame and palette as its capsule.
    private func updateCount() {
        count.geometry = geometry
        count.color = palette(hovered || pressed).count
        count.pending = pending
        count.needsDisplay = true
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
        updateCount()
        needsDisplay = true
    }
}

/// A passive layer containing only the count drawn by its measured reaction pill.
private final class ReactionCountView: NSView {
    /// The enclosing capsule’s current layout.
    var geometry: ReactionLayout.Pill?
    /// The count’s ink.
    var color: NSColor = .clear
    /// An in-flight reaction is dimmed.
    var pending = false

    /// The count matches the capsule’s coordinate system.
    override var isFlipped: Bool { true }

    /// Nothing here receives input independently of the pill.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Paints the measured count.
    override func draw(_ dirtyRect: NSRect) {
        if let geometry {
            ReactionPillFace.drawCount(geometry, color: color, pending: pending)
        }
    }
}
