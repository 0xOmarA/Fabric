public import AppKit

/// Corner, edge and inset tokens of the C35 header controls.
private enum HeaderControlMetrics {
    /// Default corner of the outlined people and call buttons.
    static let boxRadius: CGFloat = 8
    /// Hover and focus corner on the title and bare glyphs.
    static let glyphRadius: CGFloat = 6
    /// The rule drawn wholly within an outlined control.
    static let outline: CGFloat = 1
    /// The height of the privacy badge.
    static let badgeHeight: CGFloat = 20
    /// Space before the badge shield.
    static let badgeLeading: CGFloat = 6
    /// Side of the shield box.
    static let badgeIcon: CGFloat = 12
    /// Space between the shield and the label.
    static let badgeGap: CGFloat = 3
    /// Space after the badge label.
    static let badgeTrailing: CGFloat = 8
}

/// Colours of the C35 outlined header control.
package struct HeaderOutlineColours {
    /// The thin resting edge.
    package let edge: NSColor
    /// The material behind a hovered control.
    package let hover: NSColor

    /// Supplies the theme's edge and hover roles.
    package init(edge: NSColor, hover: NSColor) {
        self.edge = edge
        self.hover = hover
    }
}

/// Colour roles and optional increased contrast outline for the privacy badge.
package struct HeaderBadgeMaterial {
    /// The pill fill.
    let fill: NSColor
    /// The label and shield ink.
    let ink: NSColor
    /// The outline when displayed with increased contrast.
    let edge: NSColor?
    /// The outline thickness.
    let line: CGFloat

    /// Connects the badge to the host's appearance.
    package init(fill: NSColor, ink: NSColor, edge: NSColor?, line: CGFloat) {
        self.fill = fill
        self.ink = ink
        self.edge = edge
        self.line = line
    }
}

/// One of Slack's two outlined header buttons (C35): the facepile and the call split button. It draws a 1 pt
/// `headerButtonEdge` edge inside its bounds at `cornerRadius` and nothing inside it, so the card's own colour shows
/// through (owner/02: the huddle button's interior is the background's #1A1E24 inside a #2F3234 edge); `rowHover`
/// fills it while the pointer is over it. Its content view fills it.
open class HeaderButtonOutline: NSView {
    /// The corner radius of the edge and the hover fill.
    package private(set) var cornerRadius: CGFloat = HeaderControlMetrics.boxRadius {
        didSet { needsDisplay = true }
    }
    /// Whether the box draws its edge: off while a fill of its content draws the button (the in-call button, the Join
    /// pill).
    package private(set) var drawsEdge = true {
        didSet { needsDisplay = true }
    }
    /// Applies the outline geometry for the control's current material.
    package func showOutline(radius: CGFloat, visible: Bool) {
        cornerRadius = radius
        drawsEdge = visible
    }
    /// The view inside the box, sized to it.
    package var contentView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            contentView.map(fill)
        }
    }
    /// Whether the pointer is over the box.
    package private(set) var isHovered = false {
        didSet { needsDisplay = true }
    }
    /// The edge and hover roles of the outlined control.
    package var colours: @MainActor (NSAppearance) -> HeaderOutlineColours {
        didSet { needsDisplay = true }
    }
    /// Hears a change of hover, including when the content has its own cover.
    package var onHoverChanged: (Bool) -> Void = { _ in }

    /// Renders the outlined control in its current pointer state.
    package func showHover(_ hovered: Bool) {
        isHovered = hovered
        onHoverChanged(hovered)
    }

    /// An empty outline with the host's edge and hover colours.
    package init(colours: @escaping @MainActor (NSAppearance) -> HeaderOutlineColours) {
        self.colours = colours
        super.init(frame: .zero)
    }

    /// Boxes are built in code.
    public required init?(coder: NSCoder) { nil }

    /// Puts `view` in the box, filling it as the box resizes.
    private func fill(_ view: NSView) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }

    /// Top-left coordinates, as the header's.
    override public var isFlipped: Bool {
        true
    }

    /// The hover fill and the edge, in the box's appearance.
    override public func draw(_ dirtyRect: NSRect) {
        let colour = colours(effectiveAppearance)
        let halfLine = HeaderControlMetrics.outline / 2
        let inset = bounds.insetBy(dx: halfLine, dy: halfLine)
        let radius = max(cornerRadius - halfLine, 0)
        let shape = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius)
        if isHovered {
            colour.hover.setFill()
            shape.fill()
        }
        if drawsEdge {
            colour.edge.setStroke()
            shape.lineWidth = HeaderControlMetrics.outline
            shape.stroke()
        }
    }

    /// The edge follows the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A header button drawn as Slack's bare glyph (C35): the star, the bell, Find and More. No bezel, no box and no fill at
/// rest; `rowHover` with 6 pt corners behind the glyph while the pointer is over it.
open class HeaderGlyphControl: ActionButtonView {
    /// Whether the pointer is over the button.
    package private(set) var isHovered = false {
        didSet { refreshHover() }
    }
    /// The host's hover tint for the current appearance.
    package var hoverColour: @MainActor (NSAppearance) -> NSColor {
        didSet { refreshHover() }
    }

    /// Updates the passed pointer reach.
    package func showHover(_ hovered: Bool) { isHovered = hovered }

    /// A bare button with ready-to-use hover chrome.
    package init(hoverColour: @escaping @MainActor (NSAppearance) -> NSColor) {
        self.hoverColour = hoverColour
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        title = ""
        wantsLayer = true
        layer?.cornerRadius = HeaderControlMetrics.glyphRadius
        layer?.cornerCurve = .continuous
    }

    /// Buttons are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The hover fill behind the glyph, in the button's appearance; none at rest or while disabled.
    private func refreshHover() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isHovered && isEnabled ? hoverColour(effectiveAppearance).cgColor : nil
        }
    }

    /// The hover fill follows the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshHover()
    }

}

/// A header button over a drawn shape (the facepile's and the call split button's box, the Join pill, the in-call
/// button): its keyboard focus ring follows that shape, `ringRadius` at the corners, since a transparent button, or one
/// with neither image nor title, gives AppKit no shape to ring (3.32.5). The call controls refuse the first click from
/// another app (`refusesFirstClick`).
open class HeaderFocusControl: ActionButtonView {
    /// The corner radius of the shape the ring follows.
    package var ringRadius: CGFloat = HeaderControlMetrics.boxRadius {
        didSet { noteFocusRingMaskChanged() }
    }
    /// Whether the ring follows the shape; off, AppKit's own ring of the button's image draws (the call chevron).
    package var drawsShapedRing = true {
        didSet { noteFocusRingMaskChanged() }
    }
    /// Whether a click from another app only brings the window forward instead of acting: the call controls (the lead's
    /// decision of 2026-11-13), whose press everyone in the room sees.
    package var refusesFirstClick = false

    /// Configures the label-backed or capsule-backed focus mask.
    package init(transparentTitle: Bool = false) {
        super.init(frame: .zero)
        if transparentTitle {
            isBordered = false
            isTransparent = true
            title = ""
            ringRadius = HeaderControlMetrics.glyphRadius
        }
    }

    /// Buttons are built in code.
    public required init?(coder: NSCoder) { nil }

    /// The keyboard focus ring's shape: the button's bounds.
    override public var focusRingMaskBounds: NSRect {
        drawsShapedRing ? bounds : super.focusRingMaskBounds
    }

    /// Fills the ring's mask: the button's rounded rectangle at `ringRadius`.
    override public func drawFocusRingMask() {
        guard drawsShapedRing else {
            super.drawFocusRingMask()
            return
        }
        NSBezierPath(roundedRect: bounds, xRadius: ringRadius, yRadius: ringRadius).fill()
    }

    /// A call control takes no first click from another app; every other header control keeps AppKit's.
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        refusesFirstClick ? false : super.acceptsFirstMouse(for: event)
    }
}

/// The "Not encrypted" badge (C35): a 20 pt capsule in `notEncryptedBadge` with `shield.slash` and the words, and under
/// Increase Contrast a 1 pt `notEncryptedBadgeEdge` inside its outline (3.7.4). Not a button; it never truncates.
package final class HeaderPrivacyBadge: NSView {
    /// Resolves fill, ink and the optional high-contrast edge.
    package var material: @MainActor (NSAppearance) -> HeaderBadgeMaterial {
        didSet { needsDisplay = true }
    }
    /// The words.
    private let words: NSTextField
    /// The shield.
    private let shield = NSImageView()

    /// Creates the passive badge from localized text and a decorative shield.
    package init(title: String, hint: String, font: NSFont, image: NSImage?, material: @escaping @MainActor (NSAppearance) -> HeaderBadgeMaterial) {
        self.material = material
        words = NSTextField(labelWithString: title)
        let height = HeaderControlMetrics.badgeHeight
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: height, height: height)))
        wantsLayer = true
        layer?.cornerRadius = height / 2
        words.font = font
        shield.image = image
        for view in [shield, words] as [NSView] {
            view.setAccessibilityElement(false)
            (view as? NSControl)?.cell?.setAccessibilityElement(false)
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
        toolTip = hint
    }

    /// Badges are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Whether a click on the badge goes to the control under it: the conversation header's title, which the badge
    /// belongs to and which opens the details (B-119: a badge drawn like a pill button took the click and did nothing).
    package var passesClicks = false

    /// Nothing when the badge passes its clicks to the view under it.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        passesClicks ? nil : super.hitTest(point)
    }

    /// The badge's width: 6 pt, the shield, 3 pt, the words, 8 pt.
    package var fittingWidth: CGFloat {
        words.sizeToFit()
        return leadingText + words.frame.width + HeaderControlMetrics.badgeTrailing
    }

    /// Where the text follows the icon.
    private var leadingText: CGFloat {
        HeaderControlMetrics.badgeLeading + HeaderControlMetrics.badgeIcon + HeaderControlMetrics.badgeGap
    }

    /// Places the shield and the words from the leading edge (the right one in a right-to-left language).
    override package func layout() {
        super.layout()
        words.sizeToFit()
        let side = HeaderControlMetrics.badgeIcon
        shield.frame = CGRect(x: HeaderControlMetrics.badgeLeading, y: (bounds.height - side) / 2, width: side, height: side)
        words.frame = CGRect(x: leadingText, y: (bounds.height - words.frame.height) / 2, width: words.frame.width, height: words.frame.height)
        HorizontalLayoutMirror(self).apply(to: [shield, words])
    }

    /// Colours in the badge's appearance and contrast, with the Increase Contrast edge.
    override package func updateLayer() {
        let colours = material(effectiveAppearance)
        layer?.backgroundColor = colours.fill.cgColor
        words.textColor = colours.ink
        shield.contentTintColor = colours.ink
        layer?.borderWidth = colours.edge == nil ? 0 : colours.line
        layer?.borderColor = colours.edge?.cgColor
    }

    /// The badge draws through its layer.
    override package var wantsUpdateLayer: Bool {
        true
    }
}
