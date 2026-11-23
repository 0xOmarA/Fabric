public import AppKit

/// The measured server monogram placements in DESIGN 3.22.2 and 3.22.5.
nonisolated package enum ServerTileMetrics {
    /// The sign-in heading's server tile.
    package static let headerSide: CGFloat = 30
    /// The provider method's server tile and following space before the title.
    package static let methodSide: CGFloat = 16
    /// The corner radius of the tile inside a method.
    package static let methodRadius: CGFloat = 4
    /// The method title's gap after the server tile.
    package static let methodGap: CGFloat = 8
    /// The account tile's side used when scaling heading and tile type.
    private static let accountSide: CGFloat = 48
    /// The account tile's corner.
    private static let accountRadius: CGFloat = 13
    /// The account tile's monogram point size.
    private static let accountText: CGFloat = 25

    /// The corner at the requested placement.
    package static func radius(side: CGFloat) -> CGFloat {
        side == methodSide ? methodRadius : side * accountRadius / accountSide
    }

    /// The sign-in monogram font's measured point size.
    package static func textSize(side: CGFloat) -> CGFloat {
        (side * accountText / accountSide).rounded()
    }
}

/// A server's initial, displayed as either a sign-in heading or a provider's native button image.
open class ServerTileView: NSView {
    /// The server's monogram.
    private let initial: String
    /// Resolves the foreground and background colours.
    private let look: (NSAppearance) -> (ink: NSColor, fill: NSColor)
    /// Resolves the configured typeface at the requested point size.
    private let font: (CGFloat) -> NSFont

    /// Shows the monogram at the requested size with an optional independent label.
    package init(
        initial: String, side: CGFloat, label: String? = nil, font: @escaping (CGFloat) -> NSFont,
        look: @escaping (NSAppearance) -> (ink: NSColor, fill: NSColor)
    ) {
        self.initial = initial
        self.look = look
        self.font = font
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        if let label {
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(label)
        }
    }

    /// The tile needs the server's display data.
    public required init?(coder: NSCoder) { nil }

    /// Repaints the tile in its current appearance.
    override public func draw(_ dirtyRect: NSRect) {
        Self.draw(initial, in: bounds, font: font(ServerTileMetrics.textSize(side: bounds.width)), colours: look(effectiveAppearance))
    }

    /// The same tile as a decorative native button image.
    package static func image(
        initial: String, side: CGFloat, font: (CGFloat) -> NSFont, ink: NSColor, fill: NSColor
    ) -> NSImage {
        let monogramFont = font(ServerTileMetrics.textSize(side: side))
        return NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            draw(initial, in: rect, font: monogramFont, colours: (ink, fill))
            return true
        }
    }

    /// Draws the rounded tile and centres its initial in both placements.
    private static func draw(
        _ initial: String, in rect: CGRect, font: NSFont, colours: (ink: NSColor, fill: NSColor)
    ) {
        let radius = ServerTileMetrics.radius(side: rect.width)
        colours.fill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        let letter = NSAttributedString(string: initial, attributes: [
            .font: font, .foregroundColor: colours.ink,
        ])
        let size = letter.size()
        letter.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}
