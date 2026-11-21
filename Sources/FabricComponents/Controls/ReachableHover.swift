package import AppKit

/// A control's hover state and its fill transition when reach changes.
@MainActor
package final class ReachableHover {
    /// The animation key for the control's plate.
    package static let animationKey = "fabric.control-hover.fill"
    /// Whether the control's current look is hovered.
    package private(set) var isHovered = false

    /// Starts with the resting look.
    package init() {}

    /// Drops a reused control's previous state. The host supplies the new look.
    package func reset(layer: CALayer?) {
        isHovered = false
        layer?.removeAnimation(forKey: Self.animationKey)
    }

    /// Changes the model before the first frame. A covering view clears even an outgoing hover immediately.
    package func update(
        reachable: Bool, invalidateCoveredLook: Bool = false, fade: CFTimeInterval, layer: CALayer?, change: (Bool) -> Void
    ) {
        let isCovered = invalidateCoveredLook && !reachable
        if isCovered {
            layer?.removeAnimation(forKey: Self.animationKey)
        }
        guard reachable != isHovered else {
            return
        }
        let before = layer?.presentation()?.backgroundColor ?? layer?.backgroundColor
        isHovered = reachable
        change(reachable)
        guard !isCovered, let layer, before != layer.backgroundColor, let ink = before ?? layer.backgroundColor else {
            return
        }
        let clear = ink.copy(alpha: 0)
        let animation = CABasicAnimation(keyPath: #keyPath(CALayer.backgroundColor))
        animation.fromValue = before ?? clear
        animation.toValue = layer.backgroundColor ?? clear
        animation.duration = fade
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: Self.animationKey)
    }
}
