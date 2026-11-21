package import AppKit

/// Paints the quote, code and list decorations behind the native text editor (DESIGN 3.11.8).
package enum ComposerDocumentMark {
    /// The inline chip's inside edge, shared by the painter and its TextKit layout.
    package static let inlineBorder: CGFloat = 1
    /// The inset to either side of inline code.
    package static let inlineHorizontalInset: CGFloat = 3
    /// Padding above the inline code's ascender.
    package static let inlineTopInset: CGFloat = 2
    /// Padding below the inline code's descender.
    package static let inlineBottomInset: CGFloat = 1
    /// The inline chip has the same radius as the sent message's code chip.
    private static let inlineRadius: CGFloat = 3
    /// Block code sits inside a one-point edge.
    private static let blockBorder: CGFloat = 1
    /// Block code has a wider corner than the inline chip.
    private static let blockRadius: CGFloat = 4

    /// Draws the block's full-width surface behind its laid-out code.
    package static func codeBlock(in rect: CGRect, fill: NSColor, edge: NSColor) {
        tile(in: rect, radius: blockRadius, border: blockBorder, fill: fill, edge: edge)
    }

    /// Draws the chip inside the bounds TextKit reserves for an inline code run.
    package static func inlineCode(in rect: CGRect, fill: NSColor, edge: NSColor) {
        tile(in: rect, radius: inlineRadius, border: inlineBorder, fill: fill, edge: edge)
    }

    /// Draws the bar beside consecutive quote lines.
    package static func quote(in rect: CGRect, ink: NSColor) {
        ink.setFill()
        let radius = rect.width / 2
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// Sets the list marker on the first line's measured baseline area.
    package static func marker(_ marker: String, in rect: CGRect, font: NSFont, ink: NSColor) {
        let text = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: ink])
        text.draw(at: CGPoint(x: rect.minX, y: rect.midY - text.size().height / 2))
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
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let text = label as NSString
        let size = NSSize(width: ceil(text.size(withAttributes: attributes).width + 2 * horizontalInset),
                          height: ceil(font.ascender - font.descender + 2 * verticalInset))
        let image = NSImage(size: size, flipped: false) { rect in
            fill.setFill()
            let radius = rect.height / 2
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            text.draw(at: NSPoint(x: horizontalInset, y: verticalInset), withAttributes: attributes)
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
}

/// The colours and marker font of the current native editor appearance.
package struct ComposerDocumentDecoration {
    /// The shapes from the document's native layout.
    private let marks: [ComposerDrawnMark]
    /// The fill and edge behind a code block.
    private let block: (fill: NSColor, edge: NSColor)
    /// The fill and edge behind inline code.
    private let inline: (fill: NSColor, edge: NSColor)
    /// The bar beside a quotation.
    private let quote: NSColor
    /// The font and ink of bullets and numbers.
    private let marker: (font: NSFont, ink: NSColor)

    /// Keeps the document's geometry separate from the palette supplied by its host.
    package init(
        marks: [ComposerDrawnMark], block: (fill: NSColor, edge: NSColor), inline: (fill: NSColor, edge: NSColor),
        quote: NSColor, marker: (font: NSFont, ink: NSColor)
    ) {
        self.marks = marks
        self.block = block
        self.inline = inline
        self.quote = quote
        self.marker = marker
    }

    /// Draws only the marks reached by the native editor's paint pass.
    package func draw(in dirtyRect: CGRect) {
        for mark in marks where mark.rect.intersects(dirtyRect) {
            switch mark.kind {
            case .codeBox: ComposerDocumentMark.codeBlock(in: mark.rect, fill: block.fill, edge: block.edge)
            case .inlineCode: ComposerDocumentMark.inlineCode(in: mark.rect, fill: inline.fill, edge: inline.edge)
            case .quoteBar: ComposerDocumentMark.quote(in: mark.rect, ink: quote)
            case .marker(let text): ComposerDocumentMark.marker(text, in: mark.rect, font: marker.font, ink: marker.ink)
            }
        }
    }
}
