public import AppKit

/// A passive symbol whose surrounding row or tile supplies its meaning.
open class DecorativeImageView: NSImageView {
    /// Hides the image's cell as well as the view from accessibility.
    override public init(frame: NSRect) {
        super.init(frame: frame)
        cell?.setAccessibilityElement(false)
    }

    /// Glyphs are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Whether the glyph draws flat instead of blending with a material behind it, as a tinted list glyph must.
    package var drawsFlat = false

    /// Flat glyphs keep their tinted colour on vibrant backgrounds.
    override open var allowsVibrancy: Bool {
        drawsFlat ? false : super.allowsVibrancy
    }

    /// The row or tile owns the accessible element.
    override public func isAccessibilityElement() -> Bool {
        false
    }

    /// The symbol's system name is decorative.
    override public func accessibilityLabel() -> String? {
        nil
    }
}

/// The passive play circle over a file or transcript video. The tile keeps activation and the accessible label.
open class VideoPlayMarkView: DecorativeImageView {
    /// The usual side of the C42 play circle.
    package static let side: CGFloat = 44
    /// The point size of its play symbol.
    package static let glyphSize: CGFloat = 17
    /// Supplies the backing circle and symbol colours in the current appearance.
    private let palette: (NSAppearance) -> (fill: NSColor, ink: NSColor)

    /// Uses the tile's play symbol and roles in the current appearance.
    package init(frame: CGRect, image: NSImage?, palette: @escaping (NSAppearance) -> (fill: NSColor, ink: NSColor)) {
        self.palette = palette
        super.init(frame: frame)
        self.image = image
        imageScaling = .scaleNone
        wantsLayer = true
        refreshTint()
        updateLayer()
    }

    /// Marks are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Gives activation to the surrounding tile.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Fits the circle within the area left by the tile's other marks.
    package func placePlayCircle(in area: CGRect) {
        let side = min(Self.side, area.width, area.height)
        frame = CGRect(x: area.midX - side / 2, y: area.midY - side / 2, width: side, height: side)
        layer?.cornerRadius = side / 2
    }

    /// Refreshes the circle without invalidating the image while AppKit draws it.
    override public func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = palette(effectiveAppearance).fill.cgColor
    }

    /// The backing circle is drawn by its layer.
    override public var wantsUpdateLayer: Bool { true }

    /// Updates palette roles in the new effective appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTint()
        updateLayer()
    }

    /// Sets the symbol tint outside layer drawing so it cannot schedule that drawing again.
    private func refreshTint() {
        contentTintColor = palette(effectiveAppearance).ink
    }
}

/// The wave and reduced-motion still frame of a typing mark.
nonisolated package struct TypingDotMotion {
    /// The wave's period in seconds.
    package let duration: CFTimeInterval
    /// The delay into the wave of each successive dot.
    package let phases: [CFTimeInterval]
    /// The minimum and maximum visible opacities.
    package let opacity: ClosedRange<Float>
    /// Every dot's opacity when animation is reduced.
    package let stillOpacity: Float

    /// Supplies the design system's motion values.
    package init(duration: CFTimeInterval, phases: [CFTimeInterval], opacity: ClosedRange<Float>, stillOpacity: Float) {
        self.duration = duration
        self.phases = phases
        self.opacity = opacity
        self.stillOpacity = stillOpacity
    }

    /// A still capture of the animated mark shows its leading dot at the peak of the wave.
    package var sampleTime: CFTimeInterval { duration / 2 }

    /// The phase of one dot, with a neutral zero phase for an unknown index.
    package func phase(of index: Int) -> CFTimeInterval {
        phases.indices.contains(index) ? phases[index] : 0
    }

    /// Computes one dot's wave opacity without starting an animation.
    package func opacity(ofDot index: Int, at time: CFTimeInterval) -> Float {
        let fraction = (time + phase(of: index)).truncatingRemainder(dividingBy: duration) / duration
        let rise = fraction <= 0.5 ? fraction / 0.5 : (1 - fraction) / 0.5
        return opacity.lowerBound + (opacity.upperBound - opacity.lowerBound) * Float(rise)
    }
}

/// The three-dot typing mark shared by the list and typing line. Its surrounding text owns the accessible status.
open class TypingIndicatorView: NSView {
    /// The diameter in a list row's trailing slot.
    package static let dot: CGFloat = 3
    /// The space between dots.
    package static let gap: CGFloat = 2
    /// The width of the standard list mark.
    package static let width: CGFloat = width(of: dot)
    /// The backing layers in reading order.
    package let dots = (0..<3).map { _ in CALayer() }
    /// The dot diameter in this placement.
    package let diameter: CGFloat
    /// The wave and still opacity for the current motion settings.
    private let timing: TypingDotMotion
    /// Whether the host requests Reduce Motion.
    private let isMotionReduced: Bool
    /// Resolves the supplied role in the current appearance and contrast.
    private let colour: (NSAppearance) -> NSColor

    /// Creates a 3 pt list mark or a 4 pt typing-line mark with the host's palette and motion settings.
    package init(diameter: CGFloat, timing: TypingDotMotion, isMotionReduced: Bool, colour: @escaping (NSAppearance) -> NSColor) {
        self.diameter = diameter
        self.timing = timing
        self.isMotionReduced = isMotionReduced
        self.colour = colour
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width(of: diameter), height: diameter))
        wantsLayer = true
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: CGFloat(index) * (diameter + Self.gap), y: 0, width: diameter, height: diameter)
            dot.cornerRadius = diameter / 2
            layer?.addSublayer(dot)
        }
        setAccessibilityElement(false)
        applyLook()
    }

    /// Marks are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Measures three dots with two gaps.
    package static func width(of diameter: CGFloat) -> CGFloat {
        3 * diameter + 2 * gap
    }

    /// Re-resolves the roles when the appearance changes.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Holds a still mark under Reduce Motion or installs one staggered wave.
    private func applyLook() {
        let ink = colour(effectiveAppearance).cgColor
        for (index, dot) in dots.enumerated() {
            dot.backgroundColor = ink
            dot.removeAllAnimations()
            if isMotionReduced {
                dot.opacity = timing.stillOpacity
            } else {
                dot.opacity = timing.opacity(ofDot: index, at: timing.sampleTime)
                let keyPath = #keyPath(CALayer.opacity)
                let cycle = CAKeyframeAnimation(keyPath: keyPath)
                cycle.values = [timing.opacity.lowerBound, timing.opacity.upperBound, timing.opacity.lowerBound]
                cycle.keyTimes = [0, 0.5, 1]
                cycle.duration = timing.duration
                cycle.repeatCount = .infinity
                cycle.timeOffset = timing.phase(of: index)
                dot.add(cycle, forKey: keyPath)
            }
        }
    }
}
