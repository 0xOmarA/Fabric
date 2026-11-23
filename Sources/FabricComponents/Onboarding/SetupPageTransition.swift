package import AppKit

/// A setup step advances or returns through the same measured page transition (DESIGN 3.22.1).
nonisolated package enum SetupPageDirection: Sendable, Equatable {
    /// Show the next page.
    case forward
    /// Show the previous page.
    case backward
}

/// Applies the shared fade and directional slide before the host replaces the page's content.
@MainActor
package enum SetupPageTransition {
    /// The standard movement between sign-in and registration pages.
    private static let slideDistance: CGFloat = 8
    /// The measured swing of a refused field.
    private static let shakeDistance: CGFloat = 6
    /// The time of a complete sequence of three swings.
    private static let shakeDuration: CFTimeInterval = 0.3
    /// The field-refusal animation key used by the setup host.
    package static let shakeKey = "setupShake"

    /// The opacity-only transition key used in both layouts.
    package static let opacityKey = "setupPageOpacity"
    /// The additive, horizontal slide key used with standard motion.
    package static let positionKey = "setupPagePosition"

    /// Captures the outgoing page through Core Animation, leaving all native controls in the host's view tree.
    package static func crossfade(
        on view: NSView, moving content: NSView? = nil, direction: SetupPageDirection, duration: CFTimeInterval, includeSlide: Bool
    ) {
        guard let layer = view.layer else {
            return
        }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: opacityKey)
        slide(content ?? view, direction: direction, duration: duration, enabled: includeSlide)
    }

    /// Draws the refused field's three swings around its resting position.
    package static func shake(_ view: NSView) {
        let motion = CAKeyframeAnimation(keyPath: "position")
        motion.isAdditive = true
        motion.values = [0, -1, 1, -1, 1, -1, 1, 0].map { NSValue(point: NSPoint(x: $0 * shakeDistance, y: 0)) }
        motion.duration = shakeDuration
        view.layer?.add(motion, forKey: shakeKey)
    }

    /// Moves the new native content toward the proper edge, through its unchanged resting frame.
    package static func slide(_ view: NSView, direction: SetupPageDirection, duration: CFTimeInterval, enabled: Bool) {
        view.layer?.removeAnimation(forKey: positionKey)
        guard enabled, let layer = view.layer else {
            return
        }
        let leading = view.userInterfaceLayoutDirection == .rightToLeft ? -slideDistance : slideDistance
        let motion = CABasicAnimation(keyPath: "position.x")
        motion.fromValue = direction == .forward ? leading : -leading
        motion.toValue = 0
        motion.isAdditive = true
        motion.duration = duration
        motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(motion, forKey: positionKey)
    }
}
