public import AppKit

/// The measured disc or ring that distinguishes unread states without relying on colour.
nonisolated package enum DotBadgeShape: Sendable, Equatable {
    /// A whole disc for unread, selected tabs, or invitations.
    case disc
    /// A ring with a transparent centre for a muted conversation.
    case ring(width: CGFloat)

    /// The regular and increased-contrast ring widths from DESIGN C29.
    package static func unreadRing(increasedContrast: Bool) -> CGFloat {
        increasedContrast ? 2 : 1.5
    }
}

/// Draws a dot to its outer bounds, with any ring stroke fully inside those bounds.
nonisolated package final class DotBadgeLayer: CAShapeLayer {
    /// Installs a plate that updates immediately with a row's selection and contrast.
    override package init() {
        super.init()
        actions = [
            "bounds": NSNull(), "position": NSNull(), "path": NSNull(), "fillColor": NSNull(),
            "strokeColor": NSNull(), "lineWidth": NSNull(), "hidden": NSNull(),
        ]
    }

    /// Copies the dot's current presentation layer.
    override package init(layer: Any) {
        super.init(layer: layer)
    }

    /// Dot layers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Uses the same ellipse for a disc and the centre line of the measured ring.
    package func show(_ shape: DotBadgeShape, in rect: CGRect, colour: CGColor) {
        frame = rect
        let face = CGRect(origin: .zero, size: rect.size)
        let outline = CGMutablePath()
        switch shape {
        case .disc:
            outline.addEllipse(in: face)
            fillColor = colour
            strokeColor = nil
        case .ring(let width):
            outline.addEllipse(in: face.insetBy(dx: width / 2, dy: width / 2))
            fillColor = nil
            strokeColor = colour
            lineWidth = width
        }
        path = outline
    }
}

/// A decorative unread or invitation badge. Its row, rail tile, or tab announces what the mark means.
open class DotBadgeView: NSView {
    /// The measured diameter and render shape.
    private let diameter: CGFloat
    /// The disc or ring supplied by the badge role.
    private let shape: DotBadgeShape
    /// Resolves the current row's ink from the effective appearance.
    private let ink: @MainActor (NSAppearance) -> NSColor
    /// The shared geometric dot renderer.
    private let dot = DotBadgeLayer()

    /// Installs a badge with the measured role and a palette. The host owns its position and accessible label.
    package init(diameter: CGFloat, shape: DotBadgeShape, ink: @escaping @MainActor (NSAppearance) -> NSColor) {
        self.diameter = diameter
        self.shape = shape
        self.ink = ink
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        wantsLayer = true
        layer?.addSublayer(dot)
        setAccessibilityElement(false)
        applyLook()
    }

    /// Dot badges are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The dot's outer measure, including any ring stroke.
    override public var intrinsicContentSize: NSSize {
        NSSize(width: diameter, height: diameter)
    }

    /// Positions the badge in its assigned frame.
    override public func layout() {
        super.layout()
        applyLook()
    }

    /// Re-resolves the row's ink when its appearance changes.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Updates the dot together with its geometry.
    private func applyLook() {
        dot.show(shape, in: bounds, colour: ink(effectiveAppearance).cgColor)
    }
}
