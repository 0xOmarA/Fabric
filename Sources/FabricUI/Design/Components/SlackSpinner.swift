package import AppKit
package import SwiftUI

/// Slack's spinner (`search/030`, `search/031`, `states/039`): an open arc, three fifths of a turn with round caps, in
/// `spinnerArc` (Slack's #1D9BD1 blue), on no track, turning once every 0.8 s. Fabric draws it; no form shows the
/// system's `NSProgressIndicator` or `ProgressView` spinner. The arc is a shape layer whose resting angle is fixed and
/// turns only through a Core Animation animation, which a render (the layer's model values) never draws, so an
/// offscreen render always draws the same frame; it stands still under Reduce Motion. It is
/// hidden from VoiceOver: the words beside it ("Working…") say what runs.
///
/// ```swift
/// let spinner = SlackSpinnerView(side: SlackSpinnerView.side)
/// ```
package final class SlackSpinnerView: NSView {
    /// The default side (Slack's 16 pt, `search/031`).
    package static let side: CGFloat = 16
    /// The arc's line width.
    package static let lineWidth: CGFloat = 2
    /// The share of the turn the arc covers.
    package static let sweep: CGFloat = 0.6
    /// The time of one turn.
    package static let period: CFTimeInterval = 0.8
    /// The animation's key.
    package static let turnKey = "fabric.spinner.turn"

    /// The display options' contrast.
    package var contrast: ContrastSetting = .standard {
        didSet { updateColour() }
    }
    /// Whether the arc may turn: false under Reduce Motion.
    package var turns: Bool = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        didSet { updateTurning() }
    }
    /// The arc.
    package let arc = CAShapeLayer()
    /// The side.
    private let sideLength: CGFloat

    /// A spinner `side` points across.
    package init(side: CGFloat = SlackSpinnerView.side) {
        sideLength = side
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        arc.fillColor = nil
        arc.lineWidth = Self.lineWidth
        arc.lineCap = .round
        arc.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        layer?.addSublayer(arc)
        setAccessibilityElement(false)
        updateColour()
        updateTurning()
    }

    /// Spinners are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The spinner's size.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: sideLength, height: sideLength)
    }

    /// The arc fills the view: from the top, three fifths of the way round.
    override package func layout() {
        super.layout()
        arc.frame = bounds
        let inset = Self.lineWidth / 2
        let radius = min(bounds.width, bounds.height) / 2 - inset
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = CGMutablePath()
        let start = CGFloat.pi / 2
        path.addArc(center: centre, radius: radius, startAngle: start, endAngle: start + 2 * .pi * Self.sweep, clockwise: false)
        arc.path = path
    }

    /// Takes the new appearance's blue.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColour()
    }

    /// The arc in `spinnerArc` for this view's appearance and contrast.
    private func updateColour() {
        arc.strokeColor = FabricColor.resolved(.spinnerArc, in: DesignAppearance(effectiveAppearance, contrast: contrast)).color.cgColor
    }

    /// Adds the turn while the view may turn, and removes it otherwise.
    private func updateTurning() {
        guard turns else {
            arc.removeAnimation(forKey: Self.turnKey)
            return
        }
        guard arc.animation(forKey: Self.turnKey) == nil else {
            return
        }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * CGFloat.pi
        turn.duration = Self.period
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        arc.add(turn, forKey: Self.turnKey)
    }
}

/// Slack's spinner in SwiftUI (`SlackSpinnerView`), `side` points across, in the environment's contrast.
package struct SlackSpinner: NSViewRepresentable {
    /// The side.
    let side: CGFloat
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// Whether Reduce Motion is on.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A spinner `side` points across.
    package init(side: CGFloat = SlackSpinnerView.side) {
        self.side = side
    }

    /// The spinner.
    package func makeNSView(context: Context) -> SlackSpinnerView {
        SlackSpinnerView(side: side)
    }

    /// Follows the contrast and Reduce Motion.
    package func updateNSView(_ view: SlackSpinnerView, context: Context) {
        view.contrast = contrast
        view.turns = !reduceMotion
    }

    /// The side.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: SlackSpinnerView, context: Context) -> CGSize? {
        CGSize(width: side, height: side)
    }
}
