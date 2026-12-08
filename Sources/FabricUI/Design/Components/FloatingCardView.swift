package import AppKit
package import FabricComponents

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
    /// Whether the card stands apart from the container, as Slack's docked panes do, its rim over its own fill.
    package var standsApart: Bool
    /// Activity uses a single divider inside its shared header and body.
    package var activityDetail: Bool

    /// A placement; the conversation card alone is the trailing card in the floating layout by default, after the
    /// list pane.
    package init(
        layout: CardLayout = .floating, isLeadingPane: Bool = false, isTrailingPane: Bool = true, follows: CardNeighbour = .listPane,
        standsApart: Bool = false, activityDetail: Bool = false
    ) {
        self.layout = layout
        self.isLeadingPane = isLeadingPane
        self.isTrailingPane = isTrailingPane
        self.follows = follows
        self.standsApart = standsApart
        self.activityDetail = activityDetail
    }

    /// The separation 2.9.12 gives the card in this placement. Above the narrow width the list pane and the cards are
    /// one container, as Slack's sidebar and conversation are: in light nothing separates them but a 1 pt `hairline`
    /// along the leading edge of a card that follows another card (the thread card after the conversation); in dark
    /// each card carries its 1 pt `cardRim` inside its outline, which draws Slack's dark rim, except along the leading
    /// edge of a card that follows the list pane, which draws the one divider in its own last column, as Slack's
    /// sidebar draws its `border-right` (x 388 at 1399 pt, the conversation from 389), and of a card that follows
    /// another card, which draws Slack's grey pane divider (`paneDivider`) there instead, the card before leaving its
    /// trailing edge open. Edge to edge nothing against the list pane, and the same hairline after another card;
    /// `cardEdge` under Increase Contrast in every layout.
    package func separation(in appearance: DesignAppearance) -> CardSeparation {
        if appearance.isHighContrast {
            return .edge
        }
        if activityDetail { return follows == .field ? .none : .leadingHairline }
        switch layout {
        case .floating, .fullScreen:
            if appearance.isDark {
                switch follows {
                case .field: return .rim
                case .listPane: return .rimAfterNeighbour
                case .card: return .rimAfterCard
                }
            }
            return follows == .card ? .leadingHairline : .none
        case .edgeToEdge: return follows == .card ? .leadingHairline : .none
        }
    }

    /// Whether the card leaves its trailing edge to the card after it: in dark, in Slack's container, a card another
    /// card follows (the conversation while the thread card is open) draws no rim there, as that card's grey divider
    /// stands between them.
    package func opensTrailingEdge(in appearance: DesignAppearance) -> Bool {
        guard appearance.isDark, !appearance.isHighContrast, !isTrailingPane else {
            return false
        }
        switch layout {
        case .floating, .fullScreen: return true
        case .edgeToEdge: return false
        }
    }

    /// The radii 2.4 gives the card here. Above the narrow width and in full screen every outer corner of the container
    /// takes `cardRadius`, Slack's: the leading pane's leading corners and the trailing card's trailing corners,
    /// the bottom trailing one included, as Slack's container keeps it there; a corner the card shares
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
    /// Dark, in the container, as its leading pane: the 1 pt `cardRim` inside the outline, no shadow and no highlight.
    case rim
    /// Dark, in the container, after the list pane: the rim along every edge but the leading one, which the pane draws,
    /// so the divider between them is one rim wide.
    case rimAfterNeighbour
    /// Dark, in the container, after another card: the rim along every edge but the leading one, where Slack's 1 pt
    /// `paneDivider` runs instead, the card before leaving its trailing edge open.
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
package final class FloatingCardView: FloatingCardSurface {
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
    /// How far below the card's top its leading seam starts, while a header reaches over the card.
    package var seamTop: CGFloat = 0 {
        didSet {
            if seamTop != oldValue { needsLayout = true }
        }
    }
    /// The display-options registration.
    private var registration: DisplayOptionsRegistration?
    /// The last separation from the window's placement and appearance.
    package private(set) var appliedSeparation = CardSeparation.floating

    /// A card following this window's display options.
    package init(options: DisplayOptionsSource, frame: CGRect = .zero) {
        self.options = options
        super.init(frame: frame, initialRadii: CardPlacement().radii)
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

    /// The current look, with the contrast setting owned by this window.
    package var designAppearance: DesignAppearance {
        DesignAppearance(effectiveAppearance, contrast: options.options.contrast)
    }

    /// Resolves the shell variant before painting the shared surface.
    override package func layout() {
        super.layout()
        let appearance = designAppearance
        let separation = placement.separation(in: appearance)
        appliedSeparation = separation
        let role: ColourRole? = switch separation {
        case .edge: .cardEdge
        case .floating, .rim, .rimAfterNeighbour, .rimAfterCard: FabricColor.draws(.containerRim, in: appearance) ? .containerRim : nil
        case .none, .leadingHairline: nil
        }
        let fill = FabricColor.resolved(.cardBackground, in: appearance)
        let edge = role.map { FabricColor.resolved($0, in: appearance) }.map { placement.standsApart ? $0.over(fill) : $0 }
        let seamRole: ColourRole? = switch separation {
        case .leadingHairline: .hairline
        case .rimAfterCard: .paneDivider
        case .floating, .none, .rim, .rimAfterNeighbour, .edge: nil
        }
        let seam = seamRole.map { FabricColor.resolved($0, in: appearance).color.cgColor }
        let highlight = separation == .floating && FabricColor.draws(.cardHighlight, in: appearance)
            ? FabricColor.resolved(.cardHighlight, in: appearance).color.cgColor : nil
        let shadows = separation == .floating ? CardShadow.shadows(in: appearance).map { value in
            FloatingCardShadow(
                colour: value.colour.withAlpha(1).color.cgColor, opacity: Float(value.colour.alpha), radius: value.blur / 2, offsetY: value.offsetY)
        } : []
        applyPaint(FloatingCardPaint(
            fill: fill.color.cgColor, radii: resolvedRadii, edge: edge?.color.cgColor,
            edgeWidth: role.flatMap { $0.strokeWidth(in: appearance) } ?? 0,
            openLeadingEdge: separation == .rimAfterNeighbour || separation == .rimAfterCard, openTrailingEdge: placement.opensTrailingEdge(in: appearance),
            seam: seam, highlight: highlight, lineWidth: ShellCardMetrics.overlayLineWidth, shadows: shadows, seamTop: seamTop))
    }
}
