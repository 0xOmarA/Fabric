public import AppKit

/// A compact indeterminate work indicator. Its measured arc rests at its original angle until motion is enabled.
/// The adjacent status says what is waiting. This decorative view adds no second accessibility announcement.
open class ProgressArcView: NSView {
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

    /// The host resolves the stroke colour for the current appearance.
    package var ink: (NSAppearance) -> NSColor {
        didSet { updateColour() }
    }
    /// Whether the arc may turn: false under Reduce Motion.
    package var animates: Bool {
        didSet { updateTurning() }
    }
    /// The shapeLayer.
    package let shapeLayer = CAShapeLayer()
    /// The side.
    private let sideLength: CGFloat

    /// A spinner `side` points across.
    package init(side: CGFloat = ProgressArcView.side, animates: Bool, ink: @escaping (NSAppearance) -> NSColor) {
        sideLength = side
        self.animates = animates
        self.ink = ink
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        shapeLayer.fillColor = nil
        shapeLayer.lineWidth = Self.lineWidth
        shapeLayer.lineCap = .round
        shapeLayer.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        layer?.addSublayer(shapeLayer)
        setAccessibilityElement(false)
        updateColour()
        updateTurning()
    }

    /// Spinners are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The spinner's size.
    override public var intrinsicContentSize: NSSize {
        NSSize(width: sideLength, height: sideLength)
    }

    /// The arc fills the view: from the top, three fifths of the way round.
    override public func layout() {
        super.layout()
        shapeLayer.frame = bounds
        let inset = Self.lineWidth / 2
        let radius = min(bounds.width, bounds.height) / 2 - inset
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = CGMutablePath()
        let start = CGFloat.pi / 2
        path.addArc(center: centre, radius: radius, startAngle: start, endAngle: start + 2 * .pi * Self.sweep, clockwise: false)
        shapeLayer.path = path
    }

    /// Takes the new appearance's blue.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColour()
    }

    /// Resolves the stroke for the current display appearance.
    private func updateColour() {
        shapeLayer.strokeColor = ink(effectiveAppearance).cgColor
    }

    /// Adds the turn while the view may turn, and removes it otherwise.
    private func updateTurning() {
        guard animates else {
            shapeLayer.removeAnimation(forKey: Self.animationKey)
            return
        }
        guard shapeLayer.animation(forKey: Self.animationKey) == nil else {
            return
        }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * CGFloat.pi
        turn.duration = Self.period
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        shapeLayer.add(turn, forKey: Self.animationKey)
    }
}
