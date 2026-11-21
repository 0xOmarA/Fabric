package import AppKit

/// The template art for formatting marks that lack a native symbol.
package enum ComposerFormattingSymbols {
    /// The 16 pt template canvas.
    private static let side: CGFloat = 16
    /// The resolved stroke of the template.
    private static let stroke: CGFloat = 1.3

    /// The template glyphs currently used in the formatting strip.
    package enum Symbol {
        /// A quote with a vertical rule and three lines.
        case quote
        /// A code block with its leading brackets.
        case codeBlock
    }

    /// The surrounding button supplies the current tint.
    package static func image(_ symbol: Symbol) -> NSImage {
        switch symbol {
        case .quote: template(drawQuote)
        case .codeBlock: template(drawCodeBlock)
        }
    }

    /// A template image drawn by `draw` in a flipped 16 pt canvas.
    private static func template(_ draw: @escaping () -> Void) -> NSImage {
        let image = NSImage(size: CGSize(width: side, height: side), flipped: true) { _ in
            NSColor.labelColor.setStroke()
            draw()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The bar from top to bottom and three lines beside it: short, long, short.
    private static func drawQuote() {
        let path = NSBezierPath()
        path.lineWidth = stroke
        path.lineCapStyle = .butt
        path.move(to: CGPoint(x: 2.5, y: 1))
        path.line(to: CGPoint(x: 2.5, y: 15))
        for (y, length) in [(2.75, 8.5), (8, 11.0), (13.25, 8.5)] as [(CGFloat, CGFloat)] {
            path.move(to: CGPoint(x: 5.5, y: y))
            path.line(to: CGPoint(x: 5.5 + length, y: y))
        }
        path.stroke()
    }

    /// "</>" at the top left, and the frame round the rest: from after the "</>" along the top, down the right side,
    /// along the bottom and up the left side to under the "</>".
    private static func drawCodeBlock() {
        let code = NSBezierPath()
        code.lineWidth = stroke
        code.lineJoinStyle = .round
        code.move(to: CGPoint(x: 3.5, y: 1.5))
        code.line(to: CGPoint(x: 1, y: 4))
        code.line(to: CGPoint(x: 3.5, y: 6.5))
        code.move(to: CGPoint(x: 6.75, y: 0.5))
        code.line(to: CGPoint(x: 5, y: 7.5))
        code.move(to: CGPoint(x: 8.25, y: 1.5))
        code.line(to: CGPoint(x: 10.75, y: 4))
        code.line(to: CGPoint(x: 8.25, y: 6.5))
        code.stroke()
        let frame = NSBezierPath()
        frame.lineWidth = stroke
        frame.lineJoinStyle = .round
        let radius: CGFloat = 1.5
        frame.move(to: CGPoint(x: 12.5, y: 2.5))
        frame.line(to: CGPoint(x: 15 - radius, y: 2.5))
        frame.appendArc(from: CGPoint(x: 15, y: 2.5), to: CGPoint(x: 15, y: 2.5 + radius), radius: radius)
        frame.line(to: CGPoint(x: 15, y: 14.5 - radius))
        frame.appendArc(from: CGPoint(x: 15, y: 14.5), to: CGPoint(x: 15 - radius, y: 14.5), radius: radius)
        frame.line(to: CGPoint(x: 1.5 + radius, y: 14.5))
        frame.appendArc(from: CGPoint(x: 1.5, y: 14.5), to: CGPoint(x: 1.5, y: 14.5 - radius), radius: radius)
        frame.line(to: CGPoint(x: 1.5, y: 9.5))
        frame.stroke()
    }
}

