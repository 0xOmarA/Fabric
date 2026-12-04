package import AppKit

/// A control's hover state and its fill transition when reach changes.
@MainActor
package final class ReachableHover {
    /// The animation key for the control's plate.
    package static let animationKey = "fabric.control-hover.fill"
    /// Core Animation stores all contents transitions under this key.
    package static let contentsAnimationKey = "transition"
    /// Whether the control's current look is hovered.
    package private(set) var isHovered = false

    /// Starts with the resting look.
    package init() {}

    /// Drops a reused control's previous state. The host supplies the new look.
    package func reset(layer: CALayer?) {
        isHovered = false
        layer?.removeAnimation(forKey: Self.animationKey)
        layer?.removeAnimation(forKey: Self.contentsAnimationKey)
    }

    /// Changes the model before the first frame. A covering view clears even an outgoing hover immediately.
    package func update(
        reachable: Bool, invalidateCoveredLook: Bool = false, fade: CFTimeInterval, layer: CALayer?, fadeContents: Bool = false,
        change: (Bool) -> Void
    ) {
        let isCovered = invalidateCoveredLook && !reachable
        if isCovered {
            layer?.removeAnimation(forKey: Self.animationKey)
            if fadeContents {
                layer?.removeAnimation(forKey: Self.contentsAnimationKey)
            }
        }
        guard reachable != isHovered else {
            return
        }
        let before = layer?.presentation()?.backgroundColor ?? layer?.backgroundColor
        isHovered = reachable
        change(reachable)
        guard !isCovered, let layer else {
            return
        }
        let animation: CAAnimation
        let key: String
        if before != layer.backgroundColor, let ink = before ?? layer.backgroundColor {
            let clear = ink.copy(alpha: 0)
            let fill = CABasicAnimation(keyPath: #keyPath(CALayer.backgroundColor))
            fill.fromValue = before ?? clear
            fill.toValue = layer.backgroundColor ?? clear
            animation = fill
            key = Self.animationKey
        } else if fadeContents {
            let contents = CATransition()
            contents.type = .fade
            animation = contents
            key = Self.contentsAnimationKey
        } else {
            return
        }
        animation.duration = fade
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        Self.holdFirstFrame(animation)
        layer.add(animation, forKey: key)
    }

    /// Makes `animation` show its first frame from the moment its transaction commits. The window server can compose a
    /// frame before the animation's begin time (the commit's time), and that frame showed the layer's new model value:
    /// the whole hover plate for one frame, then the fade from nothing (Lens rounds 3 to 5: the Activity rail tile one
    /// enter in ten, Code Block and Reply in Thread, 2026-12-05). Every fade a hover starts goes through here, and so do
    /// the hover bar's and a new reaction pill's entrances, which set their final look the same way.
    package static func holdFirstFrame(_ animation: CAAnimation) {
        animation.fillMode = .backwards
    }
}
