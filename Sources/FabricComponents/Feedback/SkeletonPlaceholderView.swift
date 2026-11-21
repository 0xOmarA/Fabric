public import AppKit

/// A measured block, bar or tile in a loading surface.
package struct SkeletonPlaceholderShape {
    /// The shape's top-left position and size.
    package let frame: CGRect
    /// Its measured continuous-corner radius.
    package let radius: CGFloat

    /// The screen supplies its loading layout as measured shapes.
    package init(frame: CGRect, radius: CGFloat) {
        self.frame = frame
        self.radius = radius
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

/// The static C38 loading placeholder. Shapes are decorative parts of one named loading group.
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
        for shape in shapes {
            let layer = CALayer()
            layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull()]
            self.layer?.addSublayer(layer)
            layer.frame = shape.frame
            layer.cornerRadius = shape.radius
            layer.cornerCurve = .continuous
            layer.opacity = fade.opacity(top: shape.frame.minY, height: frame.height)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label)
        applyColours()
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
