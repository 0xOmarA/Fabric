public import AppKit

/// The flipped, appearance-aware fill, inside border and optional focus halo shared by AppKit forms.
open class AppKitFormSurface: NSView {
    /// The appearance-dependent colours of the plate, edge and focus halo.
    package var colours: (NSAppearance) -> (fill: NSColor?, edge: NSColor?, focus: NSColor?) {
        didSet { paint() }
    }
    /// The edge's width.
    package var edgeWidth: CGFloat = ComponentSlackFocus.edge {
        didSet { if edgeWidth != oldValue { needsDisplay = true } }
    }
    /// The corner radius.
    package var radius: CGFloat {
        didSet { if radius != oldValue { needsDisplay = true } }
    }
    /// The corner curve the plate and its edge share.
    private let cornerCurve: CALayerCornerCurve
    /// The edge, drawn inside the bounds.
    private let edgeLayer = ComponentInsideEdgeLayer()
    /// Room around the surface for Slack's focus halo (`ComponentSlackFocus.halo`), 0 for none: the frame reaches that far past
    /// the surface on every side while layout places the surface itself (the alignment rectangle), so the halo is drawn
    /// inside the view's bounds, where every capture of the view draws it.
    package private(set) var focusHaloOutset: CGFloat = 0
    /// The fill of a surface with a halo outset, drawn inside the outset.
    private let fillLayer = CAShapeLayer()
    /// The halo, shown while `showsFocusHalo`.
    private let haloLayer = ComponentFocusHaloLayer()
    /// A question shown over the surface (the space browser's Join All card), which is then its only part for assistive
    /// clients; nil gives the surface its own parts back, as AppKit lists them now (N28M-1: setting the children to nil
    /// left the page with none, so the rows were gone after Join All).
    package weak var accessibilityCover: NSView?

    /// The question while one covers the surface, else the surface's own parts.
    override open func accessibilityChildren() -> [Any]? {
        if let accessibilityCover {
            return [accessibilityCover]
        }
        return super.accessibilityChildren()
    }

    /// A solid `link` band this wide between the surface and its halo while the halo shows.
    package var focusBand: CGFloat = 0 {
        didSet {
            guard focusBand != oldValue, focusHaloOutset > 0 else { return }
            focusHaloOutset = ComponentSlackFocus.halo + focusBand
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// Whether the focus halo shows.
    package var showsFocusHalo = false {
        didSet { if showsFocusHalo != oldValue { needsDisplay = true } }
    }

    /// Starts a surface whose palette the host supplies.
    package init(
        radius: CGFloat, cornerCurve: CALayerCornerCurve = .continuous,
        colours: @escaping (NSAppearance) -> (fill: NSColor?, edge: NSColor?, focus: NSColor?)
    ) {
        self.radius = radius
        self.cornerCurve = cornerCurve
        self.colours = colours
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(edgeLayer)
        translatesAutoresizingMaskIntoConstraints = false
        paint()
    }

    /// Surfaces are never decoded from archives.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// The surface paints its layer.
    override open var wantsUpdateLayer: Bool {
        true
    }

    /// Makes room for Slack's focus halo around the surface (fields and boxes that take focus).
    package func reserveHaloRoom() {
        guard focusHaloOutset == 0 else { return }
        focusHaloOutset = ComponentSlackFocus.halo + focusBand
        fillLayer.zPosition = -2
        fillLayer.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        /* First in the layer's list: captures draw sublayers in list order, whatever their `zPosition`, so the fill
           stays under the edge and the field. */
        layer?.insertSublayer(haloLayer, at: 0)
        layer?.insertSublayer(fillLayer, at: 0)
        layer?.masksToBounds = false
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// The surface inside the halo room.
    override open var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: focusHaloOutset, left: focusHaloOutset, bottom: focusHaloOutset, right: focusHaloOutset)
    }

    /// Paints the plate, edge and optional focus halo.
    override open func updateLayer() {
        paint()
    }

    /// Sets the layers' colours and shapes now, so the surface's layers carry its colours before its first display, as
    /// every reader of a layer (a capture's sidecar, a test) expects of a view whose palette is known.
    private func paint() {
        let colours = colours(effectiveAppearance)
        let surface = bounds.insetBy(dx: focusHaloOutset, dy: focusHaloOutset)
        if focusHaloOutset > 0 {
            layer?.backgroundColor = nil
            fillLayer.frame = bounds
            fillLayer.path = outline(in: surface, radius: radius)
            fillLayer.fillColor = colours.fill?.cgColor
            haloLayer.placeHalo(around: surface, radius: radius, link: colours.focus?.cgColor, shown: showsFocusHalo, ring: focusBand)
        } else {
            layer?.cornerRadius = radius
            layer?.cornerCurve = cornerCurve
            layer?.backgroundColor = colours.fill?.cgColor
        }
        edgeLayer.placeEdge(in: surface, width: edgeWidth, colour: colours.edge?.cgColor) { inset, half in
            outline(in: inset, radius: max(0, radius - half))
        }
    }

    /// Uses the same curve for the fill and its inside edge.
    private func outline(in rect: CGRect, radius: CGFloat) -> CGPath {
        cornerCurve == .continuous
            ? ComponentShapes.continuousRoundedRect(rect, radius: radius)
            : ComponentShapes.roundedRect(rect, radius: radius)
    }

    /// Repaints at a new size.
    override public func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsDisplay = true
        }
    }

    /// Repaints in the new appearance.
    override open func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
        needsDisplay = true
    }
}
