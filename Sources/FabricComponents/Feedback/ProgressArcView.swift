public import AppKit

/// A compact indeterminate work indicator. Its measured arc rests at its original angle until motion is enabled.
/// The adjacent status says what is waiting. This decorative view adds no second accessibility announcement.
open class ProgressArcView: NSView {
    /// The open content arc and the tracked sign-in arc.
    package enum Variant {
        /// A standalone 216-degree arc.
        case compact
        /// A quarter turn over a dimmed ring.
        case tracked
    }

    /// The measured sizes of the tracked arc used during sign-in.
    nonisolated package enum TrackedSize: CaseIterable, Sendable {
        /// A status beside a sentence.
        case status
        /// The waiting indicator in the page body.
        case page
        /// An active primary button.
        case primary

        /// The measured side in points for this placement.
        package var side: CGFloat {
            switch self {
            case .status: 12
            case .page: 16
            case .primary: 20
            }
        }
    }

    /// The dimmed ring runs at a quarter of the arc's opacity.
    private static let trackAlpha: CGFloat = 0.25
    /// The tracked arc covers a quarter of the ring.
    private static let trackSweep: CGFloat = 0.25
    /// The narrowest ring stroke.
    private static let trackMinimumStroke: CGFloat = 1.5
    /// The track stroke is one eighth of the side.
    private static let trackStrokeRatio: CGFloat = 1.0 / 8

    /// The default side (Slack's 16 pt, `search/031`).
    package static let side: CGFloat = 16
    /// The arc's line width.
    package static let lineWidth: CGFloat = 2
    /// The share of the turn the arc covers.
    package static let sweep: CGFloat = 0.6
    /// The time of one turn.
    package static let period: CFTimeInterval = 0.8
    /// The animation's key.
    package static let animationKey = "fabric.spinner.turn"

    /// Resolves a measured arc's weight, angle and edge allowance.
    package struct Arc {
        /// The stroke's line width.
        package let stroke: CGFloat
        /// The fraction of a turn the visible line occupies.
        package let fraction: CGFloat
        /// The distance from the view boundary to the centre of the stroke.
        package let inset: CGFloat

        /// The dimensions of the supplied indicator variant.
        package init(stroke: CGFloat, fraction: CGFloat, inset: CGFloat) {
            self.stroke = stroke
            self.fraction = fraction
            self.inset = inset
        }

        /// The ordinary animated or reduced-motion progress indicator.
        package static let standard = Arc(stroke: ProgressArcView.lineWidth, fraction: ProgressArcView.sweep, inset: ProgressArcView.lineWidth / 2)
    }

    /// The host resolves the stroke colour for the current appearance.
    package var ink: (NSAppearance) -> NSColor {
        didSet { updateColour() }
    }
    /// Whether the arc may turn: false under Reduce Motion.
    package var animates: Bool {
        didSet { updateTurning() }
    }
    /// The indeterminate arc's shape layer.
    package let shapeLayer = CAShapeLayer()
    /// The dimmed track underlaid by the tracked placement.
    package let trackLayer: CAShapeLayer?
    /// The compact or tracked version chosen by the host.
    package let variant: Variant
    /// Tracked arcs turn while the view belongs to a window.
    private var mounted = false
    /// The side.
    private let sideLength: CGFloat
    /// The measured arc used by this placement.
    private let arc: Arc

    /// A measured spinner, with a supplied compact arc or the scaled sign-in background ring.
    package init(
        side: CGFloat = ProgressArcView.side, variant: Variant = .compact, animates: Bool, arc: Arc = .standard,
        ink: @escaping (NSAppearance) -> NSColor
    ) {
        sideLength = side
        self.variant = variant
        self.animates = animates
        self.arc = arc
        self.ink = ink
        trackLayer = variant == .tracked ? CAShapeLayer() : nil
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        if let trackLayer {
            install(trackLayer)
        }
        install(shapeLayer)
        shapeLayer.strokeEnd = variant == .tracked ? Self.trackSweep : 1
        setAccessibilityElement(false)
        updateColour()
        updateTurning()
    }

    /// Installs an outline layer without implicit transitions of its stroke or frame.
    private func install(_ shape: CAShapeLayer) {
        shape.fillColor = nil
        shape.lineCap = .round
        shape.lineWidth = strokeWidth
        shape.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull(), "lineWidth": NSNull()]
        layer?.addSublayer(shape)
    }

    /// Spinners are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The spinner's size.
    override public var intrinsicContentSize: NSSize {
        NSSize(width: sideLength, height: sideLength)
    }

    /// The tracked version preserves the sign-in page's top-down drawing coordinates.
    override public var isFlipped: Bool { variant == .tracked }

    /// The arc and track share the measured ring's bounds and stroke.
    override public func layout() {
        super.layout()
        let width = strokeWidth
        let inset = variant == .tracked ? width / 2 : arc.inset
        let radius = max(0, min(bounds.width, bounds.height) / 2 - inset)
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = CGMutablePath()
        let start = isFlipped ? -CGFloat.pi / 2 : CGFloat.pi / 2
        let sweep = variant == .tracked ? 1 : arc.fraction
        path.addArc(center: centre, radius: radius, startAngle: start, endAngle: start + 2 * .pi * sweep, clockwise: false)
        shapeLayer.frame = bounds
        shapeLayer.lineWidth = width
        shapeLayer.path = path
        trackLayer?.frame = bounds
        trackLayer?.lineWidth = width
        trackLayer?.path = path
    }

    /// The compact stroke uses its placement metrics. The tracked ring scales with the placement.
    private var strokeWidth: CGFloat {
        variant == .tracked ? max(Self.trackMinimumStroke, bounds.width * Self.trackStrokeRatio) : arc.stroke
    }

    /// A tracked spinner stops when the host takes it out of a window.
    override public func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        mounted = newWindow != nil
        updateTurning()
    }

    /// Takes the new appearance's blue.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColour()
    }

    /// Resolves the stroke for the current display appearance.
    private func updateColour() {
        let colour = ink(effectiveAppearance)
        shapeLayer.strokeColor = colour.cgColor
        trackLayer?.strokeColor = colour.withAlphaComponent(Self.trackAlpha).cgColor
    }

    /// Adds the turn while the view may turn, and removes it otherwise.
    private func updateTurning() {
        guard animates && (variant == .compact || mounted) else {
            shapeLayer.removeAnimation(forKey: Self.animationKey)
            return
        }
        guard shapeLayer.animation(forKey: Self.animationKey) == nil else {
            return
        }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = (isFlipped ? 2 : -2) * CGFloat.pi
        turn.duration = Self.period
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        shapeLayer.add(turn, forKey: Self.animationKey)
    }
}
