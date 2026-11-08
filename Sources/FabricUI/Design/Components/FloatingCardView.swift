package import AppKit

/// Which of 2.9.12's layouts a card sits in, and where.
nonisolated package struct CardPlacement: Sendable, Hashable {
    /// The shell's layout.
    package var layout: CardLayout
    /// Whether the card is the leading pane (the list pane takes this).
    package var isLeadingPane: Bool
    /// Whether the card is the trailing card (it meets the window's bottom trailing corner).
    package var isTrailingPane: Bool
    /// What lies before the card's leading edge, which decides the edge-to-edge seam there.
    package var follows: CardNeighbour

    /// A placement; the conversation card alone is the trailing card in the floating layout by default, after the
    /// list pane.
    package init(layout: CardLayout = .floating, isLeadingPane: Bool = false, isTrailingPane: Bool = true, follows: CardNeighbour = .listPane) {
        self.layout = layout
        self.isLeadingPane = isLeadingPane
        self.isTrailingPane = isTrailingPane
        self.follows = follows
    }

    /// The separation 2.9.12 gives the card in this placement. Above the narrow width the list pane and the cards are
    /// one container, as Slack's sidebar and conversation are: in light nothing separates them but a 1 pt `hairline`
    /// along the leading edge of a card that follows another card (the thread card after the conversation); in dark
    /// each card carries its 1 pt `cardRim` inside its outline, which draws Slack's dark divider and rim, except along
    /// the leading edge of a card that follows another card, where the card before it draws the one divider. Edge to
    /// edge nothing against the list pane, and the same hairline after another card; `cardEdge` under Increase Contrast in
    /// every layout.
    package func separation(in appearance: DesignAppearance) -> CardSeparation {
        if appearance.isHighContrast {
            return .edge
        }
        switch layout {
        case .floating, .fullScreen:
            if appearance.isDark {
                return follows == .card ? .rimAfterCard : .rim
            }
            return follows == .card ? .leadingHairline : .none
        case .edgeToEdge: return follows == .card ? .leadingHairline : .none
        }
    }

    /// The radii 2.4 gives the card here. Above the narrow width and in full screen every outer corner of the container
    /// takes `cardRadius`, Slack's 6 pt: the leading pane's leading corners and the trailing card's trailing corners,
    /// the bottom trailing one included, as Slack's container keeps 6 pt there (shell/002); a corner the card shares
    /// with a neighbour is square. Edge to edge, `cardRadius` only at the leading pane's top leading and the trailing card's top trailing corner, the
    /// window's corner at the trailing card's bottom trailing corner, every other corner square.
    package var radii: CornerRadii {
        let card = FabricMetric[.cardRadius]
        let square = FabricMetric[.cardRadiusEdge]
        switch layout {
        case .floating, .fullScreen:
            return CornerRadii(
                topLeading: isLeadingPane ? card : square, topTrailing: isTrailingPane ? card : square, bottomLeading: isLeadingPane ? card : square,
                bottomTrailing: isTrailingPane ? card : square)
        case .edgeToEdge:
            return CornerRadii(
                topLeading: isLeadingPane ? card : square,
                topTrailing: isTrailingPane ? card : square, bottomLeading: square,
                bottomTrailing: isTrailingPane ? FabricMetric[.windowCorner] : square)
        }
    }
}

/// What sits before a card's leading edge in the split (2.9.12's seams).
nonisolated package enum CardNeighbour: Sendable, Hashable, CaseIterable {
    /// The rail and the field: the card is the leading pane (the list pane itself, or a card while it is collapsed).
    case field
    /// The list pane.
    case listPane
    /// Another card (the thread card after the conversation card).
    case card
}

/// How a card separates from what is around it (2.9.6, 2.9.12).
nonisolated package enum CardSeparation: Sendable, Hashable {
    /// Floating: `cardShadow` in light, `cardRim` and `cardHighlight` in dark.
    case floating
    /// Edge to edge against the list pane or the window: nothing, since the colours differ.
    case none
    /// Edge to edge after another card, and in light after another card in the container: a 1 pt `hairline` along
    /// the leading edge.
    case leadingHairline
    /// Dark, in the container: the 1 pt `cardRim` inside the outline, no shadow and no highlight.
    case rim
    /// Dark, in the container, after another card: the rim along every edge but the leading one, which the card before
    /// draws, so the divider between them is one rim wide.
    case rimAfterCard
    /// Increase Contrast: a 1 pt `cardEdge` all round, in every layout.
    case edge
}

/// The shell's layouts (2.9.12).
nonisolated package enum CardLayout: Sendable, Hashable, CaseIterable {
    /// Slack's container: the list pane and the cards meet, 4 pt of field from the window's trailing and bottom edges.
    case floating
    /// No gutters: below `narrowWidth`, or when floating is not allowed.
    case edgeToEdge
    /// The window in full screen: square, so the cards keep fixed `cardRadius` corners.
    case fullScreen
}

/// A card's four corner radii, by reading direction.
nonisolated package struct CornerRadii: Sendable, Hashable {
    /// The top leading corner.
    package let topLeading: CGFloat
    /// The top trailing corner.
    package let topTrailing: CGFloat
    /// The bottom leading corner.
    package let bottomLeading: CGFloat
    /// The bottom trailing corner.
    package let bottomTrailing: CGFloat

    /// Four radii.
    package init(topLeading: CGFloat, topTrailing: CGFloat, bottomLeading: CGFloat, bottomTrailing: CGFloat) {
        self.topLeading = topLeading
        self.topTrailing = topTrailing
        self.bottomLeading = bottomLeading
        self.bottomTrailing = bottomTrailing
    }

    /// The same radius at every corner.
    package init(uniform radius: CGFloat) {
        self.init(topLeading: radius, topTrailing: radius, bottomLeading: radius, bottomTrailing: radius)
    }

    /// The radii less `amount`, none below 0: the outline of an edge inset by `amount` stays concentric.
    package func shrunk(by amount: CGFloat) -> CornerRadii {
        CornerRadii(
            topLeading: max(0, topLeading - amount), topTrailing: max(0, topTrailing - amount), bottomLeading: max(0, bottomLeading - amount),
            bottomTrailing: max(0, bottomTrailing - amount))
    }

    /// Whether every corner has the same radius, which a layer's `cornerRadius` can draw alone.
    package var isUniform: Bool {
        topLeading == topTrailing && topLeading == bottomLeading && topLeading == bottomTrailing
    }
}

/// The opaque rounded card of DESIGN.md C30 and 2.9.6: `cardBackground`, the container's outer corners in `cardRadius`
/// through 2.4's corner configuration, separated by its placement's `CardSeparation`: nothing or a leading hairline in
/// light and `cardRim` in dark inside Slack's container, `cardShadow` or the rim and `cardHighlight` for a card that
/// floats alone, and `cardEdge` under Increase Contrast. Used by the conversation and right cards.
///
/// On macOS 27 the card overrides `cornerConfiguration` with the placement's fixed corners and, edge to edge, the
/// trailing card's bottom trailing corner `.containerConcentric` with the window; R1's on-screen probe settles whether
/// the split view resolves the concentric corner to the window's. Offscreen, where there is no window corner, the
/// placement's radii apply.
///
/// ```swift
/// let card = FloatingCardView(options: .shared)
/// card.placement = CardPlacement(layout: .floating)
/// card.contentView.addSubview(transcript)
/// ```
package final class FloatingCardView: NSView {
    /// The rounded, clipped surface the card's content goes into.
    package let contentView: NSView
    /// The display options the card's own drawing follows (Increase Contrast gives it `cardEdge`).
    package let options: DisplayOptionsSource
    /// The placement, which sets the corners.
    package var placement = CardPlacement() {
        didSet {
            guard placement != oldValue else {
                return
            }
            if #available(macOS 27.0, *) {
                invalidateCornerConfiguration()
            }
            needsLayout = true
        }
    }
    /// The tight shadow, then the soft one (2.6.6 `cardShadow`), behind the surface.
    private let shadows = [CALayer(), CALayer()]
    /// The view above the content that draws the separation lines, so the content never covers them (a render draws
    /// subviews over their superview's own layers).
    private let overlay = CardEdgeOverlay()
    /// The dark mode's 1 pt highlight along the top.
    private let highlight = CALayer()
    /// Clips the highlight to the card's corners. The edge is not clipped: it lies inside the outline already, and a
    /// clip would shave its outer half wherever the clip's curve and the edge's differ by a fraction of a pixel.
    private let highlightClip = CALayer()
    /// The rim or the Increase Contrast edge, drawn inside the card's outline above its content.
    private let edge = InsideEdgeLayer()
    /// The edge-to-edge hairline along the leading edge after another card.
    private let seam = CALayer()
    /// The display-options registration.
    private var registration: DisplayOptionsRegistration?
    /// The radii applied last, from the system's effective radii or the placement.
    package private(set) var appliedRadii = CornerRadii(uniform: 12)
    /// The separation applied last.
    package private(set) var appliedSeparation = CardSeparation.floating

    /// The width of the edge drawn inside the card's outline (the dark rim or the Increase Contrast edge), 0 when none.
    package var edgeWidth: CGFloat {
        edge.isHidden ? 0 : edge.lineWidth
    }

    /// A card following `options`.
    package init(options: DisplayOptionsSource, frame: CGRect = .zero) {
        self.options = options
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
        registration = options.observe { [weak self] _ in
            self?.needsLayout = true
        }
    }

    /// Cards are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Cancels the observation.
    isolated deinit {
        registration?.cancel()
    }

    /// 2.4's corner configuration: the placement's fixed corners, and edge to edge the trailing card's bottom trailing
    /// corner concentric with the window's.
    @available(macOS 27.0, *)
    override package var cornerConfiguration: NSViewCornerConfiguration? {
        cardCornerConfiguration()
    }

    /// The configuration of the placement: `radii`' corners; edge to edge, the trailing card's bottom trailing corner
    /// concentric with the window's.
    @available(macOS 27.0, *)
    private func cardCornerConfiguration() -> NSViewCornerConfiguration {
        let card = NSViewCornerRadius.fixed(FabricMetric[.cardRadius])
        let square = NSViewCornerRadius.fixed(0)
        let leftToRight = userInterfaceLayoutDirection == .leftToRight
        let leading = placement.isLeadingPane ? card : square
        let trailing = placement.isTrailingPane ? card : square
        let window: NSViewCornerRadius
        switch placement.layout {
        case .floating, .fullScreen: window = trailing
        case .edgeToEdge: window = placement.isTrailingPane ? .containerConcentric : square
        }
        let bottomLeading = placement.layout == .edgeToEdge ? square : leading
        return .corners(
            topLeftRadius: leftToRight ? leading : trailing, topRightRadius: leftToRight ? trailing : leading,
            bottomLeftRadius: leftToRight ? bottomLeading : window, bottomRightRadius: leftToRight ? window : bottomLeading)
    }

    /// Lays out again when the system resolves the corners anew.
    @available(macOS 27.0, *)
    override package func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        needsLayout = true
    }

    /// The radii the card draws: the placement's (2.4). `effectiveCornerRadii` is not read: under strict memory safety
    /// the SDK's accessor is an unsafe construct outside BB 1.6's island files, and the placement gives the same
    /// values; R1's on-screen probe compares the two on a real window.
    package var resolvedRadii: CornerRadii {
        placement.radii
    }

    /// Lays the surface out and applies its corners, colours and separation.
    override package func layout() {
        super.layout()
        contentView.frame = bounds
        overlay.frame = bounds
        applyLook()
    }

    /// An appearance change re-resolves every colour (3.0 `rolesResolveAtDrawTime`).
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// The appearance the card's colours resolve in.
    package var designAppearance: DesignAppearance {
        DesignAppearance(effectiveAppearance, contrast: options.options.contrast)
    }

    /// Applies 2.9.6: the fill, the corners, and the separation of the appearance.
    private func applyLook() {
        let appearance = designAppearance
        let radii = resolvedRadii
        appliedRadii = radii
        guard let surface = contentView.layer else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        surface.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        let path = Self.path(in: bounds, radii: radii, flipped: contentView.isFlipped, leftToRight: userInterfaceLayoutDirection == .leftToRight)
        if radii.isUniform {
            surface.mask = nil
            surface.cornerRadius = radii.topLeading
        } else {
            surface.cornerRadius = 0
            let mask = CAShapeLayer()
            mask.path = path
            surface.mask = mask
        }
        highlightClip.frame = bounds
        highlightClip.masksToBounds = radii.isUniform
        highlightClip.cornerRadius = radii.isUniform ? radii.topLeading : 0
        highlightClip.cornerCurve = .continuous
        let highlightMask = CAShapeLayer()
        highlightMask.path = path
        highlightClip.mask = radii.isUniform ? nil : highlightMask
        let separation = placement.separation(in: appearance)
        appliedSeparation = separation
        surface.borderWidth = 0
        let edgeRole: ColourRole? = switch separation {
        case .edge: .cardEdge
        case .floating, .rim, .rimAfterCard: FabricColor.draws(.cardRim, in: appearance) ? .cardRim : nil
        case .none, .leadingHairline: nil
        }
        let flipped = contentView.isFlipped, leftToRight = userInterfaceLayoutDirection == .leftToRight
        let openLeading = separation == .rimAfterCard
        edge.place(in: bounds, width: edgeRole.flatMap { $0.strokeWidth(in: appearance) } ?? 0, colour: edgeRole.map { FabricColor.resolved($0, in: appearance).color.cgColor }) { inset, half in
            if openLeading {
                return Self.path(in: inset, radii: radii.shrunk(by: half), flipped: flipped, leftToRight: leftToRight, openLeading: half)
            }
            return radii.isUniform
                ? Shapes.continuousRoundedRect(inset, radius: max(0, radii.topLeading - half))
                : Self.path(in: inset, radii: radii.shrunk(by: half), flipped: flipped, leftToRight: leftToRight)
        }
        if separation == .leadingHairline {
            seam.isHidden = false
            seam.backgroundColor = FabricColor.resolved(.hairline, in: appearance).color.cgColor
            seam.frame = CGRect(x: leftToRight ? 0 : bounds.width - 1, y: 0, width: 1, height: bounds.height)
        } else {
            seam.isHidden = true
        }
        if separation == .floating, FabricColor.draws(.cardHighlight, in: appearance) {
            highlight.isHidden = false
            highlight.backgroundColor = FabricColor.resolved(.cardHighlight, in: appearance).color.cgColor
            highlight.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
        } else {
            highlight.isHidden = true
        }
        let shadowValues = separation == .floating ? CardShadow.shadows(in: appearance) : []
        for (index, shadow) in shadows.enumerated() {
            guard index < shadowValues.count else {
                shadow.isHidden = true
                continue
            }
            let value = shadowValues[index]
            shadow.isHidden = false
            shadow.frame = bounds
            shadow.shadowPath = path
            shadow.shadowColor = value.colour.withAlpha(1).color.cgColor
            shadow.shadowOpacity = Float(value.colour.alpha)
            shadow.shadowRadius = value.blur / 2
            shadow.shadowOffset = CGSize(width: 0, height: isFlipped ? value.offsetY : -value.offsetY)
        }
    }

    /// The card's outline with `radii` without its leading side: from the leading end of the top edge, `overshoot`
    /// past it so the line reaches the card's edge, round the trailing corners to the same point of the bottom edge.
    nonisolated package static func path(in rect: CGRect, radii: CornerRadii, flipped: Bool, leftToRight: Bool, openLeading overshoot: CGFloat) -> CGPath {
        let right = leftToRight ? (top: radii.topTrailing, bottom: radii.bottomTrailing) : (top: radii.topLeading, bottom: radii.bottomLeading)
        let left = leftToRight ? (top: radii.topLeading, bottom: radii.bottomLeading) : (top: radii.topTrailing, bottom: radii.bottomTrailing)
        let topY = flipped ? rect.minY : rect.maxY, bottomY = flipped ? rect.maxY : rect.minY
        let path = CGMutablePath()
        if leftToRight {
            path.move(to: CGPoint(x: rect.minX - overshoot, y: topY))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: topY), tangent2End: CGPoint(x: rect.maxX, y: bottomY), radius: right.top)
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: bottomY), tangent2End: CGPoint(x: rect.minX, y: bottomY), radius: right.bottom)
            path.addLine(to: CGPoint(x: rect.minX - overshoot, y: bottomY))
        } else {
            path.move(to: CGPoint(x: rect.maxX + overshoot, y: topY))
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: topY), tangent2End: CGPoint(x: rect.minX, y: bottomY), radius: left.top)
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: bottomY), tangent2End: CGPoint(x: rect.maxX, y: bottomY), radius: left.bottom)
            path.addLine(to: CGPoint(x: rect.maxX + overshoot, y: bottomY))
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

/// The card's top view, holding its rim, edge, highlight and seam above whatever the card's content draws. It takes no
/// clicks and is not an accessibility element.
package final class CardEdgeOverlay: NSView {
    /// Clicks pass through to the content.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Not an element.
    override package func isAccessibilityElement() -> Bool {
        false
    }
}
