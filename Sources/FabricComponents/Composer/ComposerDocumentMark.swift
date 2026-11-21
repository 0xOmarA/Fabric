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
