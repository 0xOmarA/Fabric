public import AppKit

/// A measured block, bar or tile in a loading surface.
package struct SkeletonPlaceholderShape {
    /// The shape's top-left position and size.
    package let frame: CGRect
    /// Its measured continuous-corner radius.
    package let radius: CGFloat
    /// Whether it pulses as Slack's loading bars do, unless the person reduces motion.
    package let pulses: Bool

    /// The screen supplies its loading layout as measured shapes.
    package init(frame: CGRect, radius: CGFloat, pulses: Bool = false) {
        self.frame = frame
        self.radius = radius
        self.pulses = pulses
    }
}

/// How a skeleton's shapes fade down the area it fills (3.31.2).
nonisolated package enum SkeletonPlaceholderFade: Sendable, Hashable, CaseIterable {
    /// Every shape at the role's full value: the list rows, the space tiles and the cards of search and the details
    /// sheet.
    case none
    /// The transcript's rows fade toward the bottom (`states/077`): a shape's opacity falls in a straight line from 1
    /// at the top of the area to `towardBottomFloor` at its bottom, by the shape's top edge.
    case towardBottom

    /// The opacity at the bottom of a fading area.
    package static let towardBottomFloor: Float = 0.25

    /// The opacity of a shape whose top is `top` points down an area `height` tall.
    package func opacity(top: CGFloat, height: CGFloat) -> Float {
        switch self {
        case .none:
            return 1
        case .towardBottom:
            guard height > 0 else {
                return 1
            }
            let fraction = Float(min(max(top / height, 0), 1))
            return 1 - (1 - Self.towardBottomFloor) * fraction
        }
    }
}

/// The C38 loading placeholder. Shapes are decorative parts of one named loading group.
open class SkeletonPlaceholderView: NSView {
    /// Resolves the placeholder colour in its current appearance.
    private var ink: (NSAppearance) -> NSColor

    /// Builds a static placeholder from the eventual content's measured positions.
    package init(
        shapes: [SkeletonPlaceholderShape], fade: SkeletonPlaceholderFade, label: String, frame: CGRect,
        ink: @escaping (NSAppearance) -> NSColor
    ) {
        self.ink = ink
        super.init(frame: frame)
        wantsLayer = true
        show(shapes, fade: fade)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label)
    }

    /// Fits the existing placeholder layers to a new width without replacing its host or accessibility element.
    package func show(
        _ shapes: [SkeletonPlaceholderShape], fade: SkeletonPlaceholderFade, cornerCurve: CALayerCornerCurve = .continuous
    ) {
        let kept = placeholderLayers
        for (index, shape) in shapes.enumerated() {
            let shapeLayer: CALayer
            if kept.indices.contains(index) {
                shapeLayer = kept[index]
            } else {
                shapeLayer = CALayer()
                shapeLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull()]
                layer?.addSublayer(shapeLayer)
            }
            shapeLayer.frame = shape.frame
            shapeLayer.cornerRadius = shape.radius
            shapeLayer.cornerCurve = cornerCurve
            shapeLayer.opacity = fade.opacity(top: shape.frame.minY, height: bounds.height)
            Self.pulse(shapeLayer, shape.pulses && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
        for unused in kept.dropFirst(shapes.count) {
            unused.removeFromSuperlayer()
        }
        applyColours()
    }

    /// Slack's pulse on a loading bar: its opacity eases down and back once a second.
    private static func pulse(_ layer: CALayer, _ on: Bool) {
        let key = "fabric.skeleton.pulse"
        guard on else {
            layer.removeAnimation(forKey: key)
            return
        }
        guard layer.animation(forKey: key) == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.65
        pulse.duration = 0.5
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pulse.isRemovedOnCompletion = false
        layer.add(pulse, forKey: key)
    }

    /// Skeletons are never decoded from archives.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// Updates the appearance role without replacing the measured sheets or their accessibility element.
    package func updateInk(_ ink: @escaping (NSAppearance) -> NSColor) {
        self.ink = ink
        applyColours()
    }

    /// Re-resolves colours.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The shape layers, in order.
    package var placeholderLayers: [CALayer] {
        layer?.sublayers ?? []
    }

    /// Fills every shape with the surface's role in the current appearance and contrast.
    private func applyColours() {
        let colour = ink(effectiveAppearance).cgColor
        for layer in placeholderLayers {
            layer.backgroundColor = colour
        }
    }

}
