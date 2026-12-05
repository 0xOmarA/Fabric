public import AppKit

/// One resolved shadow of a free-standing shell card.
package struct FloatingCardShadow {
    /// The opaque shadow hue and separate opacity.
    package let colour: CGColor
    /// The resolved opacity.
    package let opacity: Float
    /// The spread provided to Core Animation.
    package let radius: CGFloat
    /// The distance downward in window coordinates.
    package let offsetY: CGFloat

    /// A resolved shadow prepared for the compositor.
    package init(colour: CGColor, opacity: Float, radius: CGFloat, offsetY: CGFloat) {
        self.colour = colour
        self.opacity = opacity
        self.radius = radius
        self.offsetY = offsetY
    }
}

/// The measured outline and palette of C30, resolved for the card's placement by its window.
package struct FloatingCardPaint {
    /// The clipped content backing.
    package let fill: CGColor
    /// The four corners by reading direction.
    package let radii: CornerRadii
    /// The rim or increased-contrast line.
    package let edge: CGColor?
    /// The width of the rim or line.
    package let edgeWidth: CGFloat
    /// Whether the preceding card already supplies the leading rim.
    package let openLeadingEdge: Bool
    /// Whether the following card's divider stands in for the trailing rim.
    package let openTrailingEdge: Bool
    /// The leading divider or free-standing highlight, where each is visible.
    package let seam: CGColor?
    /// The highlighted top edge.
    package let highlight: CGColor?
    /// The resolved width of the seam and highlight.
    package let lineWidth: CGFloat
    /// How far below the card's top the seam starts: the height of a header that reaches over the card.
    package let seamTop: CGFloat
    /// The shadows the card casts where it floats.
    package let shadows: [FloatingCardShadow]

    /// A complete card appearance from the active window's theme and placement.
    package init(
        fill: CGColor, radii: CornerRadii, edge: CGColor?, edgeWidth: CGFloat,
        openLeadingEdge: Bool, openTrailingEdge: Bool = false, seam: CGColor?, highlight: CGColor?, lineWidth: CGFloat, shadows: [FloatingCardShadow],
        seamTop: CGFloat = 0
    ) {
        self.seamTop = seamTop
        self.fill = fill
        self.radii = radii
        self.edge = edge
        self.edgeWidth = edgeWidth
        self.openLeadingEdge = openLeadingEdge
        self.openTrailingEdge = openTrailingEdge
        self.seam = seam
        self.highlight = highlight
        self.lineWidth = lineWidth
        self.shadows = shadows
    }
}

/// The C30 card owns the surface, mask and decoration above its mounted content.
open class FloatingCardSurface: NSView {
    /// The opaque surface that clips the card's native child views.
    package let contentView: NSView
    /// The tight and soft shadows behind the card.
    private let shadows = [CALayer(), CALayer()]
    /// The decoration above the child views, outside their clip.
    private let overlay = CardEdgeOverlay()
    /// The card's dark-mode highlight inside its own clip.
    private let highlight = CALayer()
    /// Following the card's corners, independent of the content.
    private let highlightClip = CALayer()
    /// The rim or contrast stroke on top of the card.
    private let edge = ComponentInsideEdgeLayer()
    /// A hairline at the leading edge.
    private let seam = CALayer()
    /// The last physically applied radii.
    package private(set) var appliedRadii: CornerRadii
    /// The rim's width on each side it is drawn: the content stands inside it, as Slack's pane inside its border.
    private var rimInsets = NSEdgeInsets()

    /// The width of the visible inside outline, or zero.
    package var edgeWidth: CGFloat {
        edge.isHidden ? 0 : edge.lineWidth
    }

    /// Mounts the clipped content and its uninterrupted overlay once.
    package init(frame: CGRect, initialRadii: CornerRadii) {
        appliedRadii = initialRadii
        contentView = NSView(frame: CGRect(origin: .zero, size: frame.size))
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for shadow in shadows {
            layer?.addSublayer(shadow)
        }
        contentView.wantsLayer = true
        contentView.autoresizingMask = [.width, .height]
        contentView.layer?.cornerCurve = .continuous
        contentView.layer?.masksToBounds = true
        addSubview(contentView)
        overlay.wantsLayer = true
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        for line in [highlight, seam, highlightClip] {
            line.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
        }
        highlightClip.addSublayer(highlight)
        overlay.layer?.addSublayer(highlightClip)
        overlay.layer?.addSublayer(seam)
        overlay.layer?.addSublayer(edge)
    }

    /// A card needs its placement and palette.
    public required init?(coder: NSCoder) { nil }

    /// The content and overlaid decoration keep one frame.
    override open func layout() {
        super.layout()
        contentView.frame = contentFrame
        overlay.frame = bounds
    }

    /// The bounds less the rim, the top and leading sides read in the card's own direction.
    private var contentFrame: CGRect {
        let leftToRight = userInterfaceLayoutDirection == .leftToRight
        let left = leftToRight ? rimInsets.left : rimInsets.right
        let right = leftToRight ? rimInsets.right : rimInsets.left
        let height = max(bounds.height - rimInsets.top - rimInsets.bottom, 0)
        let y = isFlipped ? bounds.minY + rimInsets.top : bounds.minY + rimInsets.bottom
        return CGRect(x: bounds.minX + left, y: y, width: max(bounds.width - left - right, 0), height: height)
    }

    /// The host resolves the new palette during layout.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Paints the complete surface using the current placement and appearance.
    package func applyPaint(_ paint: FloatingCardPaint) {
        let radii = paint.radii
        appliedRadii = radii
        guard let surface = contentView.layer else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        surface.backgroundColor = paint.fill
        let rim = paint.edge == nil ? 0 : paint.edgeWidth
        let insets = NSEdgeInsets(top: rim, left: paint.openLeadingEdge ? 0 : rim, bottom: rim, right: paint.openTrailingEdge ? 0 : rim)
        if insets.top != rimInsets.top || insets.left != rimInsets.left || insets.bottom != rimInsets.bottom || insets.right != rimInsets.right {
            rimInsets = insets
            contentView.frame = contentFrame
        }

        let flipped = contentView.isFlipped
        let leftToRight = userInterfaceLayoutDirection == .leftToRight
        let outline = Self.path(in: bounds, radii: radii, flipped: flipped, leftToRight: leftToRight)
        let inner = radii.shrunk(by: rim)
        if radii.isUniform {
            surface.mask = nil
            surface.cornerRadius = inner.topLeading
        } else {
            surface.cornerRadius = 0
            let mask = CAShapeLayer()
            mask.path = Self.path(in: contentView.bounds, radii: inner, flipped: flipped, leftToRight: leftToRight)
            surface.mask = mask
        }
        highlightClip.frame = bounds
        highlightClip.masksToBounds = radii.isUniform
        highlightClip.cornerRadius = radii.isUniform ? radii.topLeading : 0
        highlightClip.cornerCurve = .continuous
        let highlightMask = CAShapeLayer()
        highlightMask.path = outline
        highlightClip.mask = radii.isUniform ? nil : highlightMask

        surface.borderWidth = 0
        edge.placeEdge(in: bounds, width: paint.edgeWidth, colour: paint.edge) { inset, half in
            if paint.openLeadingEdge || paint.openTrailingEdge {
                return Self.path(
                    in: inset, radii: radii.shrunk(by: half), flipped: flipped, leftToRight: leftToRight, openLeading: paint.openLeadingEdge ? half : nil,
                    openTrailing: paint.openTrailingEdge ? half : nil)
            }
            return radii.isUniform
                ? ComponentShapes.continuousRoundedRect(inset, radius: max(0, radii.topLeading - half))
                : Self.path(in: inset, radii: radii.shrunk(by: half), flipped: flipped, leftToRight: leftToRight)
        }
        let line = paint.lineWidth
        seam.isHidden = paint.seam == nil
        seam.backgroundColor = paint.seam
        let seamHeight = max(bounds.height - paint.seamTop, 0)
        seam.frame = CGRect(x: leftToRight ? 0 : bounds.width - line, y: isFlipped ? paint.seamTop : 0, width: line, height: seamHeight)
        highlight.isHidden = paint.highlight == nil
        highlight.backgroundColor = paint.highlight
        highlight.frame = CGRect(x: 0, y: bounds.height - line, width: bounds.width, height: line)

        for (index, shadow) in shadows.enumerated() {
            guard paint.shadows.indices.contains(index) else {
                shadow.isHidden = true
                continue
            }
            let value = paint.shadows[index]
            shadow.isHidden = false
            shadow.frame = bounds
            shadow.shadowPath = outline
            shadow.shadowColor = value.colour
            shadow.shadowOpacity = value.opacity
            shadow.shadowRadius = value.radius
            shadow.shadowOffset = CGSize(width: 0, height: isFlipped ? value.offsetY : -value.offsetY)
        }
    }

    /// The card's outline with `radii` without the sides given an overshoot: an open side's top and bottom edges run
    /// that far past it so the lines reach the card's edge, and the closed side keeps its corners. With both sides
    /// open, the top and bottom edges alone.
    nonisolated package static func path(
        in rect: CGRect, radii: CornerRadii, flipped: Bool, leftToRight: Bool, openLeading: CGFloat?, openTrailing: CGFloat? = nil
    ) -> CGPath {
        let right = leftToRight ? (top: radii.topTrailing, bottom: radii.bottomTrailing) : (top: radii.topLeading, bottom: radii.bottomLeading)
        let left = leftToRight ? (top: radii.topLeading, bottom: radii.bottomLeading) : (top: radii.topTrailing, bottom: radii.bottomTrailing)
        let open = leftToRight ? (left: openLeading, right: openTrailing) : (left: openTrailing, right: openLeading)
        let topY = flipped ? rect.minY : rect.maxY, bottomY = flipped ? rect.maxY : rect.minY
        let path = CGMutablePath()
        switch (open.left, open.right) {
        case (let leftOvershoot?, let rightOvershoot?):
            for y in [topY, bottomY] {
                path.move(to: CGPoint(x: rect.minX - leftOvershoot, y: y))
                path.addLine(to: CGPoint(x: rect.maxX + rightOvershoot, y: y))
            }
        case (let overshoot?, nil):
            path.move(to: CGPoint(x: rect.minX - overshoot, y: topY))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: topY), tangent2End: CGPoint(x: rect.maxX, y: bottomY), radius: right.top)
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: bottomY), tangent2End: CGPoint(x: rect.minX, y: bottomY), radius: right.bottom)
            path.addLine(to: CGPoint(x: rect.minX - overshoot, y: bottomY))
        case (nil, let overshoot?):
            path.move(to: CGPoint(x: rect.maxX + overshoot, y: topY))
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: topY), tangent2End: CGPoint(x: rect.minX, y: bottomY), radius: left.top)
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: bottomY), tangent2End: CGPoint(x: rect.maxX, y: bottomY), radius: left.bottom)
            path.addLine(to: CGPoint(x: rect.maxX + overshoot, y: bottomY))
        case (nil, nil):
            return Self.path(in: rect, radii: radii, flipped: flipped, leftToRight: leftToRight)
        }
        return path
    }

    /// The card's outline with `radii`, in a space that is flipped (top-left) or not, mirrored right to left.
    nonisolated package static func path(in rect: CGRect, radii: CornerRadii, flipped: Bool, leftToRight: Bool = true) -> CGPath {
        let left = leftToRight ? (top: radii.topLeading, bottom: radii.bottomLeading) : (top: radii.topTrailing, bottom: radii.bottomTrailing)
        let right = leftToRight ? (top: radii.topTrailing, bottom: radii.bottomTrailing) : (top: radii.topLeading, bottom: radii.bottomLeading)
        let topY = flipped ? rect.minY : rect.maxY, bottomY = flipped ? rect.maxY : rect.minY
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + left.bottom, y: bottomY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: bottomY), tangent2End: CGPoint(x: rect.maxX, y: topY), radius: right.bottom)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: topY), tangent2End: CGPoint(x: rect.minX, y: topY), radius: right.top)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: topY), tangent2End: CGPoint(x: rect.minX, y: bottomY), radius: left.top)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: bottomY), tangent2End: CGPoint(x: rect.maxX, y: bottomY), radius: left.bottom)
        path.closeSubpath()
        return path
    }
}
