package import AppKit
internal import QuartzCore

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
    /// The opacity-only transition key used in both layouts.
    package static let opacityKey = "setupPageOpacity"
    /// The additive, horizontal slide key used with standard motion.
    package static let positionKey = "setupPagePosition"

    /// Captures the outgoing page through Core Animation, leaving all native controls in the host's view tree.
    package static func begin(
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
