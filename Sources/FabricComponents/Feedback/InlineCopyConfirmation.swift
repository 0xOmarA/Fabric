public import AppKit

/// The C70 copy confirmation beside a Details link.
nonisolated package enum InlineCopyConfirmationMetrics {
    /// The caption and its backing capsule.
    package static let height: CGFloat = 24
    /// Space before and after its words.
    package static let padding: CGFloat = 10
    /// Separation from the link that performed the copy.
    package static let gap: CGFloat = 8
    /// The inside hairline.
    package static let outline: CGFloat = 1
}

/// A small copy confirmation with no pointer target or keyboard action.
open class InlineCopyConfirmation: NSView {
    /// The decorative confirmation text; the host posts the spoken announcement.
    private let label: NSTextField
    /// Places the inside edge on the capsule.
    private let placeEdge: (CGRect, CGFloat, CGFloat, CGColor?) -> Void
    /// Resolves the body text, opaque fill and hairline for this appearance.
    private let colours: (NSAppearance) -> (ink: NSColor, fill: NSColor, edge: NSColor)

    /// Builds the confirmation around a supplied label and the common inside edge.
    package init(
        label: NSTextField, edge: CALayer, placeEdge: @escaping (CGRect, CGFloat, CGFloat, CGColor?) -> Void,
        colours: @escaping (NSAppearance) -> (ink: NSColor, fill: NSColor, edge: NSColor)
    ) {
        self.label = label
        self.placeEdge = placeEdge
        self.colours = colours
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(edge)
        addSubview(label)
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        setAccessibilityElement(false)
    }

    /// The label and colors are supplied in code.
    public required init?(coder: NSCoder) { nil }

    /// Fits the words with the C70 confirmation's measured padding.
    override public var fittingSize: CGSize {
        label.sizeToFit()
        return CGSize(width: (label.frame.width + 2 * InlineCopyConfirmationMetrics.padding).rounded(.up), height: InlineCopyConfirmationMetrics.height)
    }

    /// The confirmation has no action.
    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Fits and paints the single caption and its opaque capsule.
    override public func layout() {
        super.layout()
        let colours = colours(effectiveAppearance)
        label.sizeToFit()
        label.frame.origin = CGPoint(x: ((bounds.width - label.frame.width) / 2).rounded(), y: ((bounds.height - label.frame.height) / 2).rounded())
        label.textColor = colours.ink
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let radius = bounds.height / 2
        layer?.cornerRadius = radius
        layer?.backgroundColor = colours.fill.cgColor
        placeEdge(bounds, radius, InlineCopyConfirmationMetrics.outline, colours.edge.cgColor)
        CATransaction.commit()
    }

    /// Updates the capsule's appearance in place.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
