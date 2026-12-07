package import AppKit

/// The 36 pt lead of a file under a search result or in the Files results (C64, DESIGN 3.6.3): the picture the
/// conversation already shows for the file, filling a rounded square with a hairline edge, or the file's glyph centred
/// in that square while there is no picture (a document, a picture not loaded yet, or one that failed). Decorative: the
/// row or card that holds it carries the file's accessible label.
@MainActor
package final class SearchFileLeadView: NSView {
    /// What the lead shows.
    package enum Content: Equatable {
        /// The file's symbol, centred.
        case glyph(NSImage)
        /// The file's picture, filling the square.
        case picture(CGImage)
        /// A kind's mark filling the square on the kind's tile, as Slack draws a PDF.
        case tile(NSImage)

        /// Two pictures are the same when they are the same image object; a glyph compares as an image.
        package static func == (lhs: Content, rhs: Content) -> Bool {
            switch (lhs, rhs) {
            case (.glyph(let a), .glyph(let b)), (.tile(let a), .tile(let b)): a === b
            case (.picture(let a), .picture(let b)): a === b
            default: false
            }
        }
    }

    /// The host's resolved roles for the glyph and the picture's edge.
    package struct Look {
        /// The glyph's ink.
        package let glyph: NSColor
        /// The hairline around a picture.
        package let edge: NSColor
        /// A tile's fill.
        package let tile: NSColor
        /// A tile's mark.
        package let mark: NSColor

        /// A look of the glyph's ink, the picture's edge, and a tile's fill and mark.
        package init(glyph: NSColor, edge: NSColor, tile: NSColor = .systemRed, mark: NSColor = .white) {
            self.glyph = glyph
            self.edge = edge
            self.tile = tile
            self.mark = mark
        }
    }

    /// The square's side.
    package static let side: CGFloat = 36
    /// A picture's corner radius.
    package static let radius: CGFloat = 6
    /// The side the glyph is drawn at, inside the square.
    package static let glyphSide: CGFloat = 22

    /// The glyph, shown while there is no picture.
    private let glyph = DecorativeImageView()
    /// The picture's layer, rounded and edged.
    private let picture = CALayer()
    /// Resolves the look in the current appearance.
    private let looks: (NSAppearance) -> Look
    /// What is shown now.
    package private(set) var content: Content

    /// A lead showing `content`, its roles resolved by `looks`, its picture's corners `radius` round.
    package init(_ content: Content, radius: CGFloat = SearchFileLeadView.radius, looks: @escaping (NSAppearance) -> Look) {
        self.content = content
        self.looks = looks
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        picture.contentsGravity = .resizeAspectFill
        picture.cornerRadius = radius
        layer?.cornerRadius = radius
        picture.masksToBounds = true
        picture.borderWidth = 1
        layer?.addSublayer(picture)
        glyph.imageScaling = .scaleProportionallyUpOrDown
        addSubview(glyph)
        setAccessibilityElement(false)
        show(content)
    }

    /// Leads are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `content`: a picture replaces the glyph, and the glyph comes back when the picture goes.
    package func show(_ content: Content) {
        self.content = content
        switch content {
        case .glyph(let image), .tile(let image):
            glyph.image = image
            glyph.isHidden = false
            picture.contents = nil
            picture.isHidden = true
        case .picture(let image):
            glyph.isHidden = true
            picture.contents = image
            picture.isHidden = false
        }
        needsLayout = true
        needsDisplay = true
        applyLook()
    }

    /// Whether a kind's tile is shown.
    private var isTile: Bool {
        if case .tile = content { true } else { false }
    }

    /// Whether a picture is shown.
    package var showsPicture: Bool {
        if case .picture = content { true } else { false }
    }

    /// Places the glyph in the middle and the picture over the whole square.
    override package func layout() {
        super.layout()
        let inset = (bounds.width - Self.glyphSide) / 2
        glyph.frame = isTile ? bounds : bounds.insetBy(dx: max(inset, 0), dy: max((bounds.height - Self.glyphSide) / 2, 0))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
    }

    /// Colours follow the appearance.
    override package func updateLayer() {
        super.updateLayer()
        applyLook()
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// The layer is drawn by its contents; the look is set on it.
    override package var wantsUpdateLayer: Bool { true }

    /// Sets the glyph's ink and the picture's edge for the current appearance.
    private func applyLook() {
        let look = looks(effectiveAppearance)
        glyph.contentTintColor = isTile ? look.mark : look.glyph
        effectiveAppearance.performAsCurrentDrawingAppearance {
            picture.borderColor = look.edge.cgColor
            layer?.backgroundColor = isTile ? look.tile.cgColor : nil
        }
    }

    /// The lead is decorative.
    override package func isAccessibilityElement() -> Bool {
        false
    }
}
