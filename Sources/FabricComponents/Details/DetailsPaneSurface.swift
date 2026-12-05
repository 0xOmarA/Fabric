package import AppKit

/// The details sheet and profile pane's card surface, with an optional tinted content area below the title.
package final class DetailsPaneSurface: NSView {
    /// The optional tint under the header, below the child views.
    private let tint = CALayer()
    /// The provided view or pane arrangement runs before the surface resolves its appearance.
    package var onLayout: () -> Void = {}
    /// Resolves the app's scoped card and optional body roles.
    private let colours: (NSAppearance) -> (card: NSColor, tint: NSColor?)
    /// The first point the body tint can cover.
    package var bodyTop: CGFloat = 0
    /// Whether the tab draws its rows over a tinted body field.
    package var tinted = false
    /// The ring inside the surface's rounded edge, none where nil.
    package var edge: ((NSAppearance) -> (colour: NSColor, radius: CGFloat))?
    /// Draws `edge` over the children.
    private let ring = ComponentInsideEdgeLayer()

    /// A card surface whose host supplies its semantic palette.
    package init(frame: CGRect, colours: @escaping (NSAppearance) -> (card: NSColor, tint: NSColor?)) {
        self.colours = colours
        super.init(frame: frame)
        wantsLayer = true
        tint.zPosition = -1
        layer?.addSublayer(tint)
        ring.zPosition = 10
        layer?.addSublayer(ring)
    }

    /// The panel is supplied with its palette in code.
    package required init?(coder: NSCoder) { nil }

    /// Titles start at the top.
    override package var isFlipped: Bool { true }

    /// Updates the scoped background after layout decides which tab is visible.
    override package func layout() {
        super.layout()
        onLayout()
        let palette = colours(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = palette.card.cgColor
        tint.frame = CGRect(x: 0, y: bodyTop, width: bounds.width, height: max(bounds.height - bodyTop, 0))
        tint.backgroundColor = palette.tint?.cgColor
        tint.isHidden = !tinted || palette.tint == nil
        let ringStyle = edge?(effectiveAppearance)
        ring.frame = bounds
        ring.placeEdge(in: bounds, radius: ringStyle?.radius ?? 0, width: 1, colour: ringStyle?.colour.cgColor)
        CATransaction.commit()
    }

    /// The active palette follows its host window's appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
