public import AppKit

/// The measured action pills of conversation details and either person profile (DESIGN C67, §3.13).
nonisolated package enum PillActionMetrics {
    /// The face on the sheet and popover.
    package static let compactHeight: CGFloat = 28
    /// The distance between neighboring pill actions.
    package static let gap: CGFloat = 8
    /// The corners on the sheet and popover.
    package static let compactRadius: CGFloat = 4
    /// The gap before the title field, whose ink starts two points into it.
    package static let titleGap: CGFloat = 3
    /// The horizontal clearance around a fitted details pill.
    package static let padding: CGFloat = 14
    /// Icon-only width on the sheet.
    package static let iconWidth: CGFloat = 40
    /// The slot's nominal symbol side.
    package static let symbolSide: CGFloat = 16
    /// The gap and dimensions of the trailing menu chevron.
    package static let menuGap: CGFloat = 6
    /// The chevron's image box.
    package static let menuSize = CGSize(width: 9, height: 10)
    /// The outline drawn inside the pill.
    package static let outline: CGFloat = 1
}

/// One native action with a compound title, optional glyph and optional menu indication.
open class PillAction: ActionButtonView {
    /// A shorthand for this control's metrics.
    private typealias Metrics = PillActionMetrics

    /// How the title is centred in the action's available width.
    package enum Placement: Equatable {
        /// Reserve the details pill's side clearance and named symbol box.
        case details
        /// Centre the actual title and glyph together in the popover footer.
        case profilePopover
    }

    /// Resolved by the adapter from the named appearance and enablement roles.
    package struct Palette {
        /// Backing plate for the current interaction.
        package let fill: NSColor?
        /// The title and chevron.
        package let text: NSColor
        /// The leading glyph can use a selected role.
        package let glyph: NSColor
        /// The edge's ink, absent on a split segment.
        package let outline: NSColor?

        /// Resolves the action face for a single interaction state.
        package init(fill: NSColor?, text: NSColor, glyph: NSColor, outline: NSColor?) {
            self.fill = fill
            self.text = text
            self.glyph = glyph
            self.outline = outline
        }
    }

    /// The measured role and corresponding glyph treatment.
    private let placement: Placement
    /// The fitted view for the title.
    package let words: NSTextField
    /// The room action's leading symbol.
    private let glyph = NSImageView()
    /// A menu indication inside the existing click target.
    private let chevron = NSImageView()
    /// Number of points the control can occupy vertically.
    private let height: CGFloat
    /// Its measured corner radius, also used by the focus ring.
    private let radius: CGFloat
    /// The allocated edge helper.
    private let edge: CALayer
    /// Places the shared inside edge on the face.
    private let placeEdge: (CGRect, CGFloat, CGFloat, CGColor?) -> Void
    /// The current palette across native appearances.
    package var palette: (NSAppearance, ButtonFaceState, Bool) -> Palette {
        didSet { needsLayout = true }
    }
    /// Whether the pointer reaches the button.
    package private(set) var hovered = false
    /// Whether the native button tracks a press.
    package private(set) var pressed = false
    /// The optional supplied symbol width before its surrounding padding.
    private var symbolWidth: CGFloat = Metrics.symbolSide
    /// Whether the face or its surrounding split draws the outline.
    private let outlined: Bool

    /// Installs a native target and lays its decorative children out as one action.
    package init(
        placement: Placement, words: NSTextField, height: CGFloat, radius: CGFloat, outlined: Bool, edge: CALayer,
        placeEdge: @escaping (CGRect, CGFloat, CGFloat, CGColor?) -> Void,
        palette: @escaping (NSAppearance, ButtonFaceState, Bool) -> Palette
    ) {
        self.placement = placement
        self.words = words
        self.height = height
        self.radius = radius
        self.outlined = outlined
        self.edge = edge
        self.placeEdge = placeEdge
        self.palette = palette
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: height, height: height)))
        isBordered = false
        title = ""
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = outlined ? radius : 0
        layer?.addSublayer(edge)
        for view in [glyph, words, chevron] as [NSView] {
            view.setAccessibilityElement(false)
            (view as? NSControl)?.cell?.setAccessibilityElement(false)
            addSubview(view)
        }
    }

    /// Actions are built in code.
    public required init?(coder: NSCoder) { nil }

    /// Changes the title and imagery while preserving the native click target.
    package func showPill(title: String?, image: NSImage?, width: CGFloat, menuImage: NSImage?) {
        words.stringValue = title ?? ""
        glyph.image = image
        glyph.isHidden = image == nil
        chevron.image = menuImage
        symbolWidth = width
        words.isHidden = words.stringValue.isEmpty
        chevron.isHidden = words.isHidden || menuImage == nil
    }

    /// Fits the compound title or icon to its measured placement.
    override public var intrinsicContentSize: CGSize {
        guard !words.isHidden else {
            return CGSize(width: outlined ? Metrics.iconWidth : height, height: height)
        }
        words.sizeToFit()
        /// Space reserved for a visible glyph and its gap from the title.
        let glyphSpace = glyph.isHidden ? 0 : symbolWidth + Metrics.titleGap
        /// Space reserved for a visible menu chevron and its gap from the title.
        let menu = chevron.isHidden ? 0 : Metrics.menuGap + Metrics.menuSize.width
        return CGSize(width: (words.frame.width + glyphSpace + menu + 2 * Metrics.padding).rounded(.up), height: height)
    }

    /// Resolves disabled, pressed and hovered using the common interaction state.
    package var pillState: ButtonFaceState {
        ButtonFaceState(interaction: InteractionState(isEnabled: isEnabled, isHovered: hovered, isPressed: pressed))
    }

    /// Updates the paint without remeasuring the title.
    package func setPillHovered(_ flag: Bool) {
        let reachable = flag && isEnabled
        guard reachable != hovered else {
            return
        }
        hovered = reachable
        paintFill()
    }

    /// AppKit tracking controls press precedence.
    override open func highlight(_ flag: Bool) {
        super.highlight(flag)
        let reachable = flag && isEnabled
        guard reachable != pressed else {
            return
        }
        pressed = reachable
        paintFill()
    }

    /// Disablement drops press and hover and re-resolves the glyph.
    override public var isEnabled: Bool {
        didSet {
            if !isEnabled {
                hovered = false
                pressed = false
            }
            needsLayout = true
        }
    }

    /// The subviews are one native action.
    override open func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// AppKit paints its focus ring on the same footprint as the pill.
    override public func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    /// Provides the native focus-ring bounds.
    override public var focusRingMaskBounds: NSRect { bounds }

    /// Arranges the compound title in its measured role.
    override open func layout() {
        super.layout()
        if words.isHidden {
            let side = Metrics.symbolSide
            glyph.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        } else {
            words.sizeToFit()
            let glyphSpace = glyph.isHidden ? 0 : symbolWidth + Metrics.titleGap
            let centred = ((bounds.width - glyphSpace - words.frame.width) / 2).rounded()
            let x = placement == .details ? max(Metrics.padding, ((bounds.width - intrinsicContentSize.width) / 2).rounded() + Metrics.padding) : centred
            let symbolHeight = placement == .details ? Metrics.symbolSide : symbolWidth
            let y = (bounds.height - symbolHeight) / 2
            glyph.frame = CGRect(x: x, y: placement == .details ? y : y.rounded(), width: symbolWidth, height: symbolHeight)
            let titleY = (bounds.height - words.frame.height) / 2
            words.frame.origin = CGPoint(x: x + glyphSpace, y: placement == .details ? titleY : titleY.rounded())
            chevron.frame = CGRect(x: words.frame.maxX + Metrics.menuGap, y: (bounds.height - Metrics.menuSize.height) / 2,
                                   width: Metrics.menuSize.width, height: Metrics.menuSize.height)
        }
        let colours = palette(effectiveAppearance, pillState, isEnabled)
        words.textColor = colours.text
        glyph.contentTintColor = colours.glyph
        chevron.contentTintColor = colours.text
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeEdge(bounds, radius, Metrics.outline, colours.outline?.cgColor)
        edge.isHidden = !outlined
        layer?.backgroundColor = colours.fill?.cgColor
        CATransaction.commit()
    }

    /// Native appearance re-resolves the named roles.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Paints only the change to the backing plate on hover or press.
    private func paintFill() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = palette(effectiveAppearance, pillState, isEnabled).fill?.cgColor
        CATransaction.commit()
    }
}
