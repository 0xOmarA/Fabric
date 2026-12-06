public import AppKit

/// Add People uses the Members table's large leading slot for the invitation glyph.
open class DetailsMemberActionRow: NSView {
    /// The 36 pt invitation tile and its measured continuous corners.
    private static let side = StandardRowGeometry.avatarSide
    /// Slack's Add people tile corners.
    private static let radius: CGFloat = 4
    /// Slack's add-user glyph box.
    private static let glyphSide: CGFloat = 20
    /// The member row's space from picture to text.
    private static let gap: CGFloat = 12
    /// The leading edge shared by actions and member labels.
    private let inset: CGFloat
    /// The invitation tile keeps the same dimensions across appearances.
    private let tile = NSView()
    /// The template artwork in the tile.
    private let glyph: NSImageView
    /// The action's label.
    private let label: NSTextField
    /// The semantic colours of the action's parts.
    private let colours: (NSAppearance, Bool) -> (tile: NSColor, glyph: NSColor, text: NSColor)
    /// Whether the row is hovered or pressed, which lights the tile with it.
    public var isLit = false {
        didSet { if isLit != oldValue { applyColours() } }
    }

    /// The table owns press, focus and authorization. The component supplies the full invitation row face.
    package init(inset: CGFloat, label: NSTextField, colours: @escaping (NSAppearance, Bool) -> (tile: NSColor, glyph: NSColor, text: NSColor)) {
        self.inset = inset
        self.label = label
        self.colours = colours
        glyph = DetailsGlyphs.decorativeView(SlackComposerGlyph.addUser.image(side: Self.glyphSide))
        super.init(frame: .zero)
        tile.wantsLayer = true
        tile.layer?.cornerRadius = Self.radius
        tile.layer?.cornerCurve = .continuous
        tile.addSubview(glyph)
        addSubview(tile)
        addSubview(label)
    }

    /// The table constructs the invitation row when inviting is possible.
    public required init?(coder: NSCoder) { nil }

    /// Aligns the invitation tile and label with the member portraits and names.
    override public func layout() {
        super.layout()
        let side = Self.side
        let art = CGSize(width: Self.glyphSide, height: Self.glyphSide)
        tile.frame = CGRect(x: inset, y: (bounds.height - side) / 2, width: side, height: side)
        glyph.frame = CGRect(x: (side - art.width) / 2, y: (side - art.height) / 2, width: art.width, height: art.height)
        label.sizeToFit()
        let x = tile.frame.maxX + Self.gap
        label.frame = CGRect(x: x, y: (bounds.height - label.frame.height) / 2, width: min(label.frame.width, max(bounds.width - x - inset, 0)), height: label.frame.height)
        applyColours()
    }

    /// Paints the tile, glyph and label for the appearance and the row's state.
    private func applyColours() {
        let ink = colours(effectiveAppearance, isLit)
        tile.layer?.backgroundColor = ink.tile.cgColor
        glyph.contentTintColor = ink.glyph
        label.textColor = ink.text
    }

    /// Resolves the palette after the host changes appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
