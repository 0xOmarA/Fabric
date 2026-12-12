package import AppKit

/// The geometry of Slack's actions over a hovered row of its list with previews, measured on the reference Slack's DMs
/// view (`p-activity_ia4_page__item__actions`, 2026-12-05).
nonisolated package enum RowActionsBarMetrics {
    /// The box's top under the row's top.
    package static let top: CGFloat = 8
    /// The box's trailing edge in from the row's.
    package static let trailing: CGFloat = 12
    /// The room round the buttons inside the box.
    package static let padding: CGFloat = 4
    /// The box's corners.
    package static let radius: CGFloat = 12
    /// The ring outside the box's edge (Slack's `0 0 0 1px` shadow).
    package static let ring: CGFloat = 1
    /// How far the shadow falls under the box (Slack's `0 1px 2px 0 #0000000c`).
    package static let shadowDrop: CGFloat = 1
    /// The shadow's blur.
    package static let shadowBlur: CGFloat = 2
    /// The shadow's black, the same in light and dark.
    package static let shadowAlpha: CGFloat = 0.047
    /// How far the view reaches past the box on every side, for the ring and the shadow.
    package static let reach: CGFloat = 4
    /// A button's side: Slack's 32 pt message action.
    package static let button = IconButtonShape.messageAction.side
    /// The More actions glyph's square: Slack's 18 px icon.
    package static let glyphSide: CGFloat = 18
    /// A dot of the glyph: Slack's 3.5 units of 20 at 18 px.
    package static let glyphDot: CGFloat = 3.15
    /// The space between the glyph's dots, their centres 6.25 units of 20 apart at 18 px.
    package static let glyphGap: CGFloat = 2.475

    /// The box of a bar of `buttons` in a row of `bounds` whose y grows down, measured from the row's left edge, its last
    /// button `lastWidth` wide when given.
    package static func box(buttons: Int, inRow bounds: CGRect, lastWidth: CGFloat? = nil) -> CGRect {
        let width = 2 * padding + CGFloat(buttons) * button - (buttons > 0 ? button - (lastWidth ?? button) : 0)
        return CGRect(x: bounds.maxX - trailing - width, y: bounds.minY + top, width: width, height: 2 * padding + button)
    }

    /// The view's frame round `box`.
    package static func frame(around box: CGRect) -> CGRect {
        box.insetBy(dx: -reach, dy: -reach)
    }
}

/// Slack's actions over the hovered row of its list with previews (C34; `p-activity_ia4_page__item__actions` on the
/// reference Slack's DMs view, 2026-12-05): a box 8 pt under the row's top whose trailing edge stands 12 pt in from the
/// row's, 4 pt of padding round 32 pt message actions, 12 pt corners, filled with Slack's primary base and ringed 1 pt
/// outside its edge, a faint shadow falling 1 pt under it. Slack's bar holds Add to-do and More actions; the host gives
/// the buttons it offers.
///
/// The view reaches `RowActionsBarMetrics.reach` past the box on every side for the ring and the shadow. Only the box
/// takes clicks, and a click on the box between its buttons does nothing, as on Slack's bar.
///
/// ```swift
/// let bar = RowActionsBar(buttons: [more], fill: .textBackgroundColor, ring: .separatorColor)
/// bar.frame = RowActionsBarMetrics.frame(around: RowActionsBarMetrics.box(buttons: 1, inRow: row.bounds))
/// ```
package final class RowActionsBar: NSView {
    /// The buttons, leading to trailing.
    package let buttons: [NSView]
    /// The last button's width, where it is narrower than the others as Slack's file card's More is.
    private let lastWidth: CGFloat?
    /// The box's fill.
    package var fill: NSColor {
        didSet { needsDisplay = true }
    }
    /// The ring outside the box's edge.
    package var ring: NSColor {
        didSet { needsDisplay = true }
    }

    /// A bar of `buttons`, its box filled with `fill` and ringed with `ring`, each resolved in the appearance that draws, its
    /// last button `lastWidth` wide when given.
    package init(buttons: [NSView], fill: NSColor, ring: NSColor, lastWidth: CGFloat? = nil) {
        self.buttons = buttons
        self.lastWidth = lastWidth
        self.fill = fill
        self.ring = ring
        super.init(frame: .zero)
        buttons.forEach(addSubview)
        // The buttons are the elements an assistive application reads; the box around them is none.
        setAccessibilityElement(false)
    }

    /// The bar is built in code.
    package required init?(coder: NSCoder) { nil }

    /// The buttons are placed from the top.
    override package var isFlipped: Bool { true }

    /// The box in the view's bounds.
    package var box: CGRect {
        // Before the first measurement, insetting a zero frame produces CGRect.null with infinite origins.
        let inset = bounds.insetBy(dx: RowActionsBarMetrics.reach, dy: RowActionsBarMetrics.reach)
        return inset.isNull ? .zero : inset
    }

    /// A new size places the buttons at once, so they stand right in the pass that framed the bar.
    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeButtons()
    }

    /// The buttons follow the box.
    override package func layout() {
        super.layout()
        placeButtons()
    }

    /// The buttons side by side inside the box's padding.
    private func placeButtons() {
        let box = self.box
        guard !box.isEmpty else { return }
        let side = RowActionsBarMetrics.button
        var x = box.minX + RowActionsBarMetrics.padding
        for (index, button) in buttons.enumerated() where !button.isHidden {
            let width = index == buttons.count - 1 ? lastWidth ?? side : side
            button.frame = CGRect(x: x, y: box.minY + RowActionsBarMetrics.padding, width: width, height: side)
            x += width
        }
    }

    /// The box with its shadow, then the ring round it, over the shadow as Slack's first shadow lies over its second.
    override package func draw(_ dirtyRect: NSRect) {
        let box = self.box
        guard !box.isEmpty else { return }
        let metrics = RowActionsBarMetrics.self
        let shape = NSBezierPath(roundedRect: box, xRadius: metrics.radius, yRadius: metrics.radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(metrics.shadowAlpha)
        shadow.shadowOffset = NSSize(width: 0, height: -metrics.shadowDrop)
        shadow.shadowBlurRadius = metrics.shadowBlur
        shadow.set()
        fill.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        let outer = box.insetBy(dx: -metrics.ring, dy: -metrics.ring)
        let band = NSBezierPath(roundedRect: outer, xRadius: metrics.radius + metrics.ring, yRadius: metrics.radius + metrics.ring)
        band.append(shape)
        band.windingRule = .evenOdd
        ring.setFill()
        band.fill()
    }

    /// The colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Only the box takes the pointer; the reach round it passes clicks to the row. The point is in the superview's
    /// coordinates, where the box is the frame without the reach on every side.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        frame.insetBy(dx: RowActionsBarMetrics.reach, dy: RowActionsBarMetrics.reach).contains(point) ? super.hitTest(point) : nil
    }

    /// A click on the box between the buttons does nothing: it neither opens nor selects the row.
    override package func mouseDown(with event: NSEvent) {}

    /// Slack's More actions glyph on the bar: its 20-unit dots drawn at 18 px, three of 3.15 pt with their centres
    /// 5.625 pt apart, in the middle of an 18 pt square, so the image lands on whole points and draws crisp.
    package static func moreGlyph() -> NSImage {
        let metrics = RowActionsBarMetrics.self
        return DetailsGlyphs.verticalEllipsis(side: metrics.glyphSide, dot: metrics.glyphDot, gap: metrics.glyphGap)
    }
}
