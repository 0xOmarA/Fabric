public import AppKit

/// One count pill under a search result's text: a glyph and a count ("1" replies), or an emoji alone.
package struct SearchResultPill: Equatable {
    /// The glyph before the words, drawn in the pill's ink; nil for an emoji pill.
    package let glyph: NSImage?
    /// The count, or the emoji.
    package let words: String
    /// Whether the words are an emoji, drawn in colour at the emoji size.
    package let emoji: Bool

    /// A pill of `glyph` and `words`.
    package init(glyph: NSImage?, words: String, emoji: Bool = false) {
        self.glyph = glyph
        self.words = words
        self.emoji = emoji
    }
}

/// The row of count pills under a search result's text (replies, reactions), as Slack's result card draws them.
@MainActor
package final class SearchResultPillsView: NSView {
    /// A pill's measures and type.
    package struct Look {
        /// The pill's fill, edge and ink.
        let fill: NSColor
        let edge: NSColor
        let ink: NSColor
        /// The count's font and the emoji's font.
        let font: NSFont
        let emojiFont: NSFont

        /// A look of these colours and fonts.
        package init(fill: NSColor, edge: NSColor, ink: NSColor, font: NSFont, emojiFont: NSFont) {
            self.fill = fill
            self.edge = edge
            self.ink = ink
            self.font = font
            self.emojiFont = emojiFont
        }
    }

    /// The padding inside a pill's edge, the glyph's side, the glyph-to-count gap, the gap between pills and the emoji's
    /// box width.
    private let padding: CGFloat
    private let glyphSide: CGFloat
    private let glyphGap: CGFloat
    private let pillGap: CGFloat
    private let emojiWidth: CGFloat
    /// The look in an appearance.
    private let look: (NSAppearance) -> Look

    /// The pills drawn.
    package var pills: [SearchResultPill] = [] {
        didSet {
            if pills != oldValue {
                invalidateIntrinsicContentSize()
                needsDisplay = true
            }
        }
    }

    /// A row measured by these insets, in `look`.
    package init(
        padding: CGFloat, glyphSide: CGFloat, glyphGap: CGFloat, pillGap: CGFloat, emojiWidth: CGFloat, look: @escaping (NSAppearance) -> Look
    ) {
        self.padding = padding
        self.glyphSide = glyphSide
        self.glyphGap = glyphGap
        self.pillGap = pillGap
        self.emojiWidth = emojiWidth
        self.look = look
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Rows are built in code only.
    public required init?(coder: NSCoder) { nil }

    /// The pills' frames along the row.
    private func frames(in look: Look) -> [CGRect] {
        var x: CGFloat = 0
        return pills.map { pill in
            let width = 2 * padding + contentWidth(of: pill, look: look)
            defer { x += width + pillGap }
            return CGRect(x: x, y: 0, width: ceil(width * 100) / 100, height: bounds.height)
        }
    }

    /// The width of a pill's glyph and words.
    private func contentWidth(of pill: SearchResultPill, look: Look) -> CGFloat {
        if pill.emoji { return emojiWidth }
        let words = (pill.words as NSString).size(withAttributes: [.font: look.font]).width
        return (pill.glyph == nil ? 0 : glyphSide + (pill.words.isEmpty ? 0 : glyphGap)) + words
    }

    /// The row's width.
    override public var intrinsicContentSize: NSSize {
        let look = look(effectiveAppearance)
        let widths = pills.map { 2 * padding + contentWidth(of: $0, look: look) }
        return NSSize(width: ceil(widths.reduce(0, +) + CGFloat(max(widths.count - 1, 0)) * pillGap), height: NSView.noIntrinsicMetric)
    }

    /// Draws each pill: its rounded plate and edge, its glyph and its words.
    override public func draw(_ dirtyRect: NSRect) {
        let look = look(effectiveAppearance)
        for (pill, frame) in zip(pills, frames(in: look)) {
            let plate = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: frame.height / 2 - 0.5, yRadius: frame.height / 2 - 0.5)
            look.fill.setFill()
            plate.fill()
            look.edge.setStroke()
            plate.lineWidth = 1
            plate.stroke()
            var x = frame.minX + padding
            if pill.emoji {
                let size = (pill.words as NSString).size(withAttributes: [.font: look.emojiFont])
                (pill.words as NSString).draw(
                    at: CGPoint(x: x + (emojiWidth - size.width) / 2, y: frame.midY - size.height / 2), withAttributes: [.font: look.emojiFont])
                continue
            }
            if let glyph = pill.glyph {
                let tinted = NSImage(size: glyph.size, flipped: false) { rect in
                    glyph.draw(in: rect)
                    look.ink.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: CGRect(x: x, y: frame.midY - glyphSide / 2, width: glyphSide, height: glyphSide))
                x += glyphSide + glyphGap
            }
            let font = look.font
            let baseline = frame.midY + (font.ascender + font.descender) / 2
            (pill.words as NSString).draw(at: CGPoint(x: x, y: baseline - font.ascender), withAttributes: [.font: font, .foregroundColor: look.ink])
        }
    }

    /// Clicks go to the card.
    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Top-left coordinates.
    override public var isFlipped: Bool { true }

    /// Colours follow the appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
