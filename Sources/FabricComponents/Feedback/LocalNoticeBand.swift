public import AppKit
internal import QuartzCore

/// The C47 transcript notice that places a private or verification notice in the message column.
open class LocalNoticeBand: NSView {
    /// Resolved drawing roles for the current appearance.
    package struct Look {
        /// Background of the whole band.
        let fill: NSColor
        /// Background of the avatar tile.
        let tile: NSColor
        /// Ink for the symbol and optional eye.
        let glyph: NSColor
        /// Optional high-contrast separators.
        let edge: NSColor?

        /// Supplies the colors resolved by the transcript's host.
        package init(fill: NSColor, tile: NSColor, glyph: NSColor, edge: NSColor? = nil) {
            self.fill = fill
            self.tile = tile
            self.glyph = glyph
            self.edge = edge
        }
    }

    /// The symbol inside the 36 pt avatar tile.
    package static let symbolSize: CGFloat = 17
    /// The private visibility mark.
    package static let eyeSize: CGFloat = 11
    /// The avatar tile's side.
    private static let tileSide: CGFloat = 36
    /// The total width and height of the centered symbol view.
    private static let symbolBox: CGFloat = 20
    /// Space at the top and bottom of the band.
    private static let inset: CGFloat = 8
    /// Space above the remedies and between them.
    private static let actionGap: CGFloat = 8

    /// The tile that stands in the avatar column.
    package let tile = NSView()
    /// The notice's centered tile mark.
    package let symbol: NSImageView
    /// The private visibility icon, where appropriate.
    package let eye: NSImageView?
    /// The visibility explanation or request timestamp.
    package let visibility: NSTextField
    /// The notice's main sentence.
    package let sentence: NSTextField
    /// An optional explanation below the main sentence.
    package let detail: NSTextField?
    /// The host's permitted actions, in reading order.
    package let buttons: [NSButton]
    /// The transcript's leading inset.
    private let margin: CGFloat
    /// The transcript's gap from artwork to text.
    private let avatarGap: CGFloat
    /// Resolves the current contrast and appearance.
    private let look: (NSAppearance) -> Look
    /// The high-contrast separators while installed.
    private var edges: [CALayer] = []

    /// Uses the host's already resolved text, glyphs and actions.
    package init(
        visibility: NSTextField, sentence: NSTextField, detail: NSTextField?, buttons: [NSButton],
        symbol: NSImage?, eye: NSImage?, margin: CGFloat, avatarGap: CGFloat, look: @escaping (NSAppearance) -> Look
    ) {
        self.visibility = visibility
        self.sentence = sentence
        self.detail = detail
        self.buttons = buttons
        self.symbol = NSImageView(image: symbol ?? NSImage())
        self.eye = eye.map(NSImageView.init(image:))
        self.margin = margin
        self.avatarGap = avatarGap
        self.look = look
        super.init(frame: CGRect(x: 0, y: 0, width: 700, height: 100))
        wantsLayer = true
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 8
        tile.layer?.cornerCurve = .continuous
        let artwork: [NSView] = [tile, self.symbol] + [self.eye].compactMap { $0 }
        let copy: [NSView] = [visibility, sentence] + [detail].compactMap { $0 }
        artwork.forEach(addSubview)
        copy.forEach(addSubview)
        for button in buttons {
            button.keyEquivalent = ""
            addSubview(button)
        }
        for icon in [self.symbol, self.eye].compactMap({ $0 }) {
            icon.setAccessibilityElement(false)
            icon.cell?.setAccessibilityElement(false)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(visibility.stringValue + ", " + sentence.stringValue)
        applyColours()
    }

    /// The timestamp keeps equal-width numbers without changing the other text attributes.
    package static func applyTabularFont(_ font: NSFont, to label: NSTextField) {
        label.font = font
        let tabular = NSMutableAttributedString(attributedString: label.attributedStringValue)
        tabular.addAttribute(.font, value: font, range: NSRange(location: 0, length: tabular.length))
        label.attributedStringValue = tabular
    }

    /// The band is assembled from resolved content for each notice.
    public required init?(coder: NSCoder) { nil }

    /// Positions run down from the top of the transcript band.
    override public var isFlipped: Bool { true }

    /// Applies the same text and avatar columns across each state.
    override public func layout() {
        super.layout()
        let textX = margin + Self.tileSide + avatarGap
        let width = max(40, bounds.width - textX - margin)
        tile.frame = CGRect(x: margin, y: Self.inset, width: Self.tileSide, height: Self.tileSide)
        let centering = (Self.tileSide - Self.symbolBox) / 2
        symbol.frame = CGRect(x: margin + centering, y: Self.inset + centering, width: Self.symbolBox, height: Self.symbolBox)
        eye?.frame = CGRect(x: textX, y: 10, width: 14, height: 12)
        visibility.sizeToFit()
        visibility.frame.origin = CGPoint(x: eye == nil ? textX : textX + 16, y: Self.inset)
        var y = visibility.frame.maxY + 2
        for label in [sentence] + [detail].compactMap({ $0 }) {
            let height = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
            label.frame = CGRect(x: textX, y: y, width: width, height: height)
            y += height + 2
        }
        y += Self.actionGap - 2
        var x = textX
        for button in buttons {
            button.frame.origin = CGPoint(x: x, y: y)
            x += button.frame.width + Self.actionGap
        }
        applyColours()
    }

    /// Fits the shared bottom inset below the last visible block.
    package var contentHeight: CGFloat {
        (buttons.last?.frame.maxY ?? detail?.frame.maxY ?? sentence.frame.maxY) + Self.inset
    }

    /// Resolves the appearance after an effective system change.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// Updates the filled tile and any high-contrast separators.
    private func applyColours() {
        let appearance = look(effectiveAppearance)
        layer?.backgroundColor = appearance.fill.cgColor
        tile.layer?.backgroundColor = appearance.tile.cgColor
        symbol.contentTintColor = appearance.glyph
        eye?.contentTintColor = appearance.glyph
        edges.forEach { $0.removeFromSuperlayer() }
        edges = []
        if let edge = appearance.edge {
            for y in [0, bounds.height - 1] {
                let line = CALayer()
                line.frame = CGRect(x: 0, y: y, width: bounds.width, height: 1)
                line.backgroundColor = edge.cgColor
                layer?.addSublayer(line)
                edges.append(line)
            }
        }
    }
}
