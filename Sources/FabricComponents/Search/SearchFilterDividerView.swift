public import AppKit

/// The C64 hairline that separates two filter groups sharing the same line.
open class SearchFilterDividerView: NSView {
    /// The line's measured point width.
    package let stroke: CGFloat
    /// Resolves the ink for the active appearance.
    private let ink: (NSAppearance) -> NSColor

    /// A passive divider with a measured stroke.
    package init(stroke: CGFloat, ink: @escaping (NSAppearance) -> NSColor) {
        self.stroke = stroke
        self.ink = ink
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// The divider's owner supplies the measured ink and width.
    public required init?(coder: NSCoder) { nil }

    /// A row break already separates the groups, so only inline neighbours get a divider.
    package func fits(after left: CGFloat, before nextWidth: CGFloat, gap: CGFloat, lineEnd: CGFloat) -> Bool {
        left + 2 * gap + stroke + nextWidth <= lineEnd
    }

    /// Places the measured line in its own slot.
    override public func draw(_ dirtyRect: NSRect) {
        ink(effectiveAppearance).setFill()
        CGRect(x: bounds.midX - stroke / 2, y: bounds.minY, width: stroke, height: bounds.height).fill()
    }

    /// Appearance changes invalidate the hairline's ink.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The hairline absorbs no actions.
    override public func hitTest(_ point: NSPoint) -> NSView? { nil }
}
