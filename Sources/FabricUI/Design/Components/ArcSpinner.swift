package import AppKit

/// Slack's loading spinner (`search/030`, `search/031`): an open arc of `spinnerArc` turning in a 16 pt square (14 pt
/// where a row is small), its stroke an eighth of the side with round ends, never the system's `NSProgressIndicator`.
/// It turns while `isSpinning` and shows nothing once stopped, as a spinner with nothing to wait on.
///
/// ```swift
/// let spinner = ArcSpinner()
/// spinner.startAnimation()    // while the server is asked
/// spinner.stopAnimation()     // once it answered
/// ```
package final class ArcSpinner: NSView {
    /// The share of the circle the arc covers: Slack's open "C".
    package static let sweep: CGFloat = 0.62
    /// One turn's length.
    static let turn: CFTimeInterval = 0.9
    /// The arc.
    private let arc = CAShapeLayer()
    /// Whether it turns.
    package private(set) var isSpinning = false

    /// A stopped spinner in a `side` pt square.
    package init(side: CGFloat = 16) {
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        arc.fillColor = nil
        arc.lineCap = .round
        arc.strokeStart = 0
        arc.strokeEnd = Self.sweep
        layer?.addSublayer(arc)
        isHidden = true
        setAccessibilityElement(false)
    }

    /// Spinners are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The arc's colour, resolved in the spinner's appearance.
    package var arcColour: CGColor? {
        arc.strokeColor
    }

    /// Shows the spinner and turns it.
    package func startAnimation() {
        isSpinning = true
        isHidden = false
        guard arc.animation(forKey: "turn") == nil else {
            return
        }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * CGFloat.pi
        turn.duration = Self.turn
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        arc.add(turn, forKey: "turn")
    }

    /// Stops turning and hides the spinner.
    package func stopAnimation() {
        isSpinning = false
        isHidden = true
        arc.removeAnimation(forKey: "turn")
    }

    /// Places the arc in the square.
    override package func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        let line = max(1.5, (side / 8).rounded(.toNearestOrAwayFromZero))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        arc.lineWidth = line
        arc.path = Shapes.ellipse(CGRect(x: line / 2, y: line / 2, width: side - line, height: side - line))
        arc.strokeColor = FabricColor.resolved(.spinnerArc, in: DesignAppearance(effectiveAppearance)).color.cgColor
        CATransaction.commit()
    }

    /// The arc follows the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
