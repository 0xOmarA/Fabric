package import AppKit
internal import Synchronization

/// Paints the quote, code and list decorations behind the native text editor (DESIGN 3.11.8).
package enum ComposerDocumentMark {
    /// Block code sits inside a one-point edge.
    private static let blockBorder: CGFloat = 1
    /// Block code has a wider corner than the inline chip.
    private static let blockRadius: CGFloat = 4

    /// Draws the block's full-width surface behind its laid-out code.
    package static func codeBlock(in rect: CGRect, fill: NSColor, edge: NSColor) {
        tile(in: rect, radius: blockRadius, border: blockBorder, fill: fill, edge: edge)
    }

    /// Draws the bar beside consecutive quote lines.
    package static func quote(in rect: CGRect, ink: NSColor) {
        ink.setFill()
        let radius = rect.width / 2
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// Sets the list marker on the first line's measured baseline area. A bullet is drawn as the shape Slack's box draws
    /// from its icon font, at the message list's sizes, centred where its character would stand.
    package static func marker(_ marker: String, in rect: CGRect, font: NSFont, ink: NSColor) {
        let text = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: ink])
        let size = text.size()
        let origin = CGPoint(x: rect.minX, y: rect.midY - size.height / 2)
        let base = font.pointSize
        let centre = CGPoint(x: origin.x + size.width / 2, y: origin.y + font.ascender - base * 4.5 / 15)
        switch marker {
        case "\u{2022}", "\u{25E6}":
            let side = base * 6.5 / 15
            let dot = CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side)
            if marker == "\u{2022}" {
                ink.setFill()
                NSBezierPath(ovalIn: dot).fill()
            } else {
                let stroke = base * 1.25 / 15
                let ring = NSBezierPath(ovalIn: dot.insetBy(dx: stroke / 2, dy: stroke / 2))
                ring.lineWidth = stroke
                ink.setStroke()
                ring.stroke()
            }
        case "\u{25AA}":
            let side = base * 7 / 15
            let corner = base / 15
            ink.setFill()
            NSBezierPath(roundedRect: CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side), xRadius: corner, yRadius: corner).fill()
        default:
            text.draw(at: origin)
        }
    }

    /// Keeps the full stroke inside the space TextKit reserved.
    private static func tile(in rect: CGRect, radius: CGFloat, border: CGFloat, fill: NSColor, edge: NSColor) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: border / 2, dy: border / 2), xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        edge.setStroke()
        path.lineWidth = border
        path.stroke()
    }
}

/// An indivisible mention glyph and its placement on AppKit's text baseline.
nonisolated package enum ComposerMentionGlyph {
    /// Space on either side of the text.
    private static let horizontalInset: CGFloat = 5
    /// Space above and below the font's ascent and descent.
    private static let verticalInset: CGFloat = 1

    /// Supplies the image and its baseline without changing attachment identity or coding.
    package static func render(_ label: String, font: NSFont, ink: NSColor, fill: NSColor) -> (image: NSImage, bounds: CGRect) {
        // AppKit can ask the image to draw off the main thread.
        let text = Mutex(NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: ink]))
        let size = NSSize(width: ceil(text.withLock { $0.size().width } + 2 * horizontalInset),
                          height: ceil(font.ascender - font.descender + 2 * verticalInset))
        let image = NSImage(size: size, flipped: false) { @Sendable rect in
            fill.setFill()
            let radius = rect.height / 2
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            text.withLock { $0.draw(at: NSPoint(x: horizontalInset, y: verticalInset)) }
            return true
        }
        return (image, NSRect(x: 0, y: font.descender - verticalInset, width: size.width, height: size.height))
    }
}

/// A link whose text is its address, drawn as one glyph the way Slack's composer draws it: the link icon, then the address
/// without its scheme, on a faint tile.
nonisolated package enum ComposerLinkChipGlyph {
    /// Space on either side of the content.
    private static let horizontalInset: CGFloat = 2
    /// Space above and below the font's ascent and descent.
    private static let verticalInset: CGFloat = 1
    /// The link icon's side.
    private static let iconSide: CGFloat = 15
    /// Space between the icon and the address.
    private static let iconGap: CGFloat = 4
    /// How far the icon's foot sits below the baseline.
    private static let iconDrop: CGFloat = 1.875
    /// The tile's corner radius.
    private static let radius: CGFloat = 2
    /// `address` as the chip reads it: without its scheme.
    package static func label(of address: String) -> String {
        if let separator = address.range(of: "://") {
            return String(address[separator.upperBound...])
        }
        if let colon = address.firstIndex(of: ":") {
            return String(address[address.index(after: colon)...])
        }
        return address
    }

    /// The chip's image and its placement on the text baseline, at most `widest` across, its address cut at the end to fit.
    package static func render(
        _ label: String, font: NSFont, ink: NSColor, fill: NSColor, widest: CGFloat = .greatestFiniteMagnitude
    ) -> (image: NSImage, bounds: CGRect) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = Mutex(NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style]))
        let room = max(widest - 2 * horizontalInset - iconSide - iconGap, 0)
        let textWidth = min(ceil(text.withLock { $0.size().width }), floor(room))
        let height = ceil(font.ascender - font.descender + 2 * verticalInset)
        let size = NSSize(width: ceil(2 * horizontalInset + iconSide + iconGap + textWidth), height: height)
        let descender = font.descender
        let lineHeight = font.ascender - font.descender
        let image = NSImage(size: size, flipped: false) { @Sendable rect in
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            let baseline = verticalInset - descender
            let tinted = NSImage(size: CGSize(width: iconSide, height: iconSide), flipped: false) { @Sendable inside in
                IconOutline.link.image(side: iconSide).draw(in: inside)
                ink.set()
                inside.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: CGRect(x: horizontalInset, y: baseline - iconDrop, width: iconSide, height: iconSide))
            let textRect = CGRect(x: horizontalInset + iconSide + iconGap, y: verticalInset, width: textWidth, height: lineHeight)
            text.withLock { $0.draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
            return true
        }
        return (image, NSRect(x: 0, y: font.descender - verticalInset, width: size.width, height: size.height))
    }
}

/// One mark as drawn: what it is and where, in the text view's coordinates.
nonisolated package struct ComposerDrawnMark: Equatable {
    /// What is drawn.
    package let kind: ComposerMarkKind
    /// Where.
    package let rect: CGRect

    /// Receives geometry already measured by the document's TextKit layout.
    package init(kind: ComposerMarkKind, rect: CGRect) {
        self.kind = kind
        self.rect = rect
    }
}

/// The kinds of mark.
nonisolated package enum ComposerMarkKind: Equatable {
    /// A list item's bullet or number, drawn in the text's colour.
    case marker(String)
    /// A quote's bar, the message list's `quoteBar`.
    case quoteBar
    /// A code block's box behind its lines, the message list's `codeBlockFill` with its `codeBlockEdge`.
    case codeBox
    /// Inline code's chip behind its run, the message list's `inlineCodeFill` with its `inlineCodeEdge`.
    case inlineCode
    /// A divider's line, the message list's horizontal rule.
    case rule
}

/// The colours and marker font of the current native editor appearance.
package struct ComposerDocumentDecoration {
    /// The shapes from the document's native layout.
    private let marks: [ComposerDrawnMark]
    /// The fill and edge behind a code block.
    private let block: (fill: NSColor, edge: NSColor)
    /// The measured inside edge and colours behind inline code.
    private let inline: (fill: NSColor, edge: NSColor, border: CGFloat, radius: CGFloat)
    /// The bar beside a quotation.
    private let quote: NSColor
    /// The font and ink of bullets and numbers.
    private let marker: (font: NSFont, ink: NSColor)
    /// A divider's line.
    private let rule: NSColor

    /// Keeps the document's geometry separate from the palette supplied by its host.
    package init(
        marks: [ComposerDrawnMark], block: (fill: NSColor, edge: NSColor),
        inline: (fill: NSColor, edge: NSColor, border: CGFloat, radius: CGFloat),
        quote: NSColor, marker: (font: NSFont, ink: NSColor), rule: NSColor = .separatorColor
    ) {
        self.marks = marks
        self.block = block
        self.inline = inline
        self.quote = quote
        self.marker = marker
        self.rule = rule
    }

    /// Draws only the marks reached by the native editor's paint pass.
    package func draw(in dirtyRect: CGRect) {
        for mark in marks where mark.rect.intersects(dirtyRect) {
            switch mark.kind {
            case .codeBox: ComposerDocumentMark.codeBlock(in: mark.rect, fill: block.fill, edge: block.edge)
            case .inlineCode:
                InlineCodeChip.draw(in: mark.rect, border: inline.border, radius: inline.radius, fill: inline.fill, edge: inline.edge)
            case .quoteBar: ComposerDocumentMark.quote(in: mark.rect, ink: quote)
            case .marker(let text): ComposerDocumentMark.marker(text, in: mark.rect, font: marker.font, ink: marker.ink)
            case .rule:
                rule.setFill()
                mark.rect.fill()
            }
        }
    }
}
