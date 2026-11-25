package import AppKit

/// The refused field's shake. A page change has no motion of its own: the new page shows in one frame, every part
/// final (DECISIONS.md, Motion 1-3).
@MainActor
package enum SetupPageTransition {
    /// The measured swing of a refused field.
    private static let shakeDistance: CGFloat = 6
    /// The time of a complete sequence of three swings.
    private static let shakeDuration: CFTimeInterval = 0.3
    /// The field-refusal animation key used by the setup host.
    package static let shakeKey = "setupShake"

    /// Draws the refused field's three swings around its resting position.
    package static func shake(_ view: NSView) {
        let motion = CAKeyframeAnimation(keyPath: "position")
        motion.isAdditive = true
        motion.values = [0, -1, 1, -1, 1, -1, 1, 0].map { NSValue(point: NSPoint(x: $0 * shakeDistance, y: 0)) }
        motion.duration = shakeDuration
        view.layer?.add(motion, forKey: shakeKey)
    }
}
