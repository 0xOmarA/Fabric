import AppKit
import FabricTestHarness
import Foundation
import QuartzCore

/// DESIGN.md 5.5 `MotionRecorder`: runs one animated step of a surface and records every animation the step added to
/// the layers under a view (each layer's `animationKeys()` with the animated key path of each animation), for
/// `MotionAudit` to judge against Reduce Motion. Motion is never rendered (DESIGN.md 5.3), so this is how a surface's
/// motion is checked.
@MainActor
enum MotionRecorder {
    /// Runs `action` and returns the step named `name` with the animations it added under `root`.
    static func record(step name: String, kind: MotionStepKind, expected: [String], under root: NSView, _ action: () -> Void) -> MotionStep {
        let before = Set(animations(under: root).map(Seen.init))
        action()
        CATransaction.flush()
        let added = animations(under: root).filter { !before.contains(Seen($0)) }
        return MotionStep(name: name, kind: kind, expected: expected, animations: added)
    }

    /// Every animation currently on a layer under `root`, its own layer included.
    static func animations(under root: NSView) -> [LayerAnimation] {
        guard let layer = root.layer else {
            return root.subviews.flatMap(animations(under:))
        }
        var found: [LayerAnimation] = []
        var index = 0
        func walk(_ layer: CALayer) {
            let base = layer.name ?? (layer.delegate as? NSView).map { NSStringFromClass(type(of: $0)) } ?? "CALayer"
            let name = "\(base)[\(index)]"
            index += 1
            for key in layer.animationKeys() ?? [] {
                guard let animation = layer.animation(forKey: key) else {
                    continue
                }
                for keyPath in keyPaths(of: animation, key: key) {
                    found.append(LayerAnimation(layer: name, key: key, keyPath: keyPath))
                }
            }
            for sublayer in layer.sublayers ?? [] {
                walk(sublayer)
            }
        }
        walk(layer)
        return found
    }

    /// The properties `animation` animates: its key path, each member's for a group, `transition` for a transition.
    private static func keyPaths(of animation: CAAnimation, key: String) -> [String] {
        switch animation {
        case let group as CAAnimationGroup: (group.animations ?? []).flatMap { keyPaths(of: $0, key: key) }
        case let property as CAPropertyAnimation: [property.keyPath ?? key]
        case is CATransition: ["transition"]
        default: [key]
        }
    }

    /// One animation as the before-and-after comparison sees it.
    private struct Seen: Hashable {
        /// The layer's name.
        let layer: String
        /// The animation's key.
        let key: String

        /// The comparison form of `animation`.
        init(_ animation: LayerAnimation) {
            layer = animation.layer
            key = animation.key
        }
    }
}
