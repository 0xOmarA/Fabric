public import AppKit

/// A composer plate resolves its palette in the current appearance and keeps one measured inside border.
open class ComposerSurfacePlate: NSView {
    /// The current face and outline are supplied as roles by the caller.
    package var colours: () -> (fill: NSColor?, edge: NSColor?) {
        didSet { needsDisplay = true }
    }
    /// The radius of the plate's round corners, circular as CSS draws them.
    package var plateRadius: CGFloat {
        didSet { needsDisplay = true }
    }
    /// A selected token can use a more prominent edge than its normal plate.
    package var outlineWidth = ComposerFieldMetrics.edge {
        didSet { needsDisplay = true }
    }

    /// A measured plate with dynamic colours.
    package init(radius: CGFloat, colours: @escaping () -> (fill: NSColor?, edge: NSColor?)) {
        plateRadius = radius
        self.colours = colours
        super.init(frame: .zero)
        wantsLayer = true
    }

    /// Plates are installed in code.
    public required init?(coder: NSCoder) { nil }

    /// Accessories use the composer coordinate system.
    override public var isFlipped: Bool { true }

    /// The native layer draws the face and border.
    override public var wantsUpdateLayer: Bool { true }

    /// Resolves dynamic roles when the appearance changes, even if the geometry stays the same.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Draws the face and its inside edge in the effective appearance.
    override public func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let palette = colours()
            InteractionTreatmentLayer.placeFace(
                on: layer, geometry: InteractionGeometry(radius: plateRadius, continuous: false), fill: palette.fill)
            layer?.borderWidth = palette.edge == nil ? 0 : outlineWidth
            layer?.borderColor = palette.edge?.cgColor
        }
    }
}
