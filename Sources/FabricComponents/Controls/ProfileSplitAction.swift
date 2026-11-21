public import AppKit

/// The outlined split action in a profile (DESIGN §3.13.3).
nonisolated package enum ProfileSplitActionMetrics {
    /// Height shared by the two segments.
    package static let height: CGFloat = 30
    /// The profile control's continuous corners.
    package static let radius: CGFloat = 8
    /// The action for opening the menu.
    package static let menuWidth: CGFloat = 24
    /// The nominal pre-layout width.
    package static let initialWidth: CGFloat = 80
    /// The dividing line's recess from either edge.
    package static let dividerInset: CGFloat = 6
}

/// An outlined profile action with an optional neighboring menu.
open class ProfileSplitAction: NSView {
    /// A shorthand for the measured profile placement.
    private typealias Metrics = ProfileSplitActionMetrics
    /// The primary native action.
    private let primary: NSButton
    /// Its menu button, hidden when the current action has no menu.
    private let menuButton: NSButton
    /// The divider between the two click targets.
    private let divider = CALayer()
    /// The inside edge used by both variants.
    private let placeEdge: (CGRect, CGFloat, CGFloat, CGColor?) -> Void
    /// Supplies fill and outline in the active appearance.
    private let colours: (NSAppearance) -> (fill: NSColor, outline: NSColor)

    /// Installs the native actions and the common edge.
    package init(
        primary: NSButton, menu: NSButton, edge: CALayer, placeEdge: @escaping (CGRect, CGFloat, CGFloat, CGColor?) -> Void,
        colours: @escaping (NSAppearance) -> (fill: NSColor, outline: NSColor)
    ) {
        self.primary = primary
        menuButton = menu
        self.placeEdge = placeEdge
        self.colours = colours
        super.init(frame: CGRect(x: 0, y: 0, width: Metrics.initialWidth, height: Metrics.height))
        wantsLayer = true
        layer?.cornerRadius = Metrics.radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.addSublayer(divider)
        layer?.addSublayer(edge)
        addSubview(primary)
        addSubview(menu)
    }

    /// Split actions are built with native controls.
    public required init?(coder: NSCoder) { nil }

    /// Both targets start at the top of the fitted row.
    override public var isFlipped: Bool { true }

    /// The main action fills the menu's slot when it has no available menu.
    override public func layout() {
        super.layout()
        let palette = colours(effectiveAppearance)
        let menuWidth = menuButton.isHidden ? 0 : min(Metrics.menuWidth, bounds.width)
        let mainWidth = bounds.width - menuWidth
        primary.frame = CGRect(x: 0, y: 0, width: mainWidth, height: bounds.height)
        menuButton.frame = CGRect(x: mainWidth, y: 0, width: menuWidth, height: bounds.height)
        let stroke = PillActionMetrics.outline
        let inset = Metrics.dividerInset
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = palette.fill.cgColor
        divider.isHidden = menuButton.isHidden
        divider.frame = CGRect(x: mainWidth - stroke / 2, y: inset, width: stroke, height: max(bounds.height - 2 * inset, 0))
        divider.backgroundColor = palette.outline.cgColor
        placeEdge(bounds, Metrics.radius, stroke, palette.outline.cgColor)
        CATransaction.commit()
    }

    /// The split's palette follows its appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
