package import AppKit

/// The name-row context and one-line quotation of a message reply (DESIGN C52).
@MainActor
package enum MessageReplyInk {
    /// The width reserved for the reply arrow and space before the name.
    private static let contextGutter: CGFloat = 17
    /// The name's semibold face uses this size in the standard transcript.
    package static let emphasizedPointSize: CGFloat = 12.5
    /// The reply arrow and quiet quote-state icons share this symbol size.
    package static let symbolPointSize: CGFloat = 11
    /// The width of the leading quote rule.
    private static let quoteWidth: CGFloat = 4
    /// The gap after the leading rule.
    private static let quoteGap: CGFloat = 8
    /// The space between a state icon and its quoted sentence.
    private static let iconGap: CGFloat = 4

    /// The measured text of the name-row context.
    @MainActor
    package struct Context {
        /// The context text with the named person emphasized.
        private let words: NSAttributedString

        /// Styles the localized context and its optional named person.
        package init(text: String, name: String?, font: NSFont, emphasis: NSFont, main: NSColor, secondary: NSColor) {
            let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: secondary])
            if let name, let range = text.range(of: name, options: .backwards) {
                result.addAttributes([.font: emphasis, .foregroundColor: main], range: NSRange(range, in: text))
            }
            words = result
        }

        /// The whole width with its arrow lane, used before the host fits the line into the name row.
        package var fittingWidth: CGFloat { ceil(contextGutter + words.size().width) }

        /// Draws the same measured words and arrow, mirrored along with the host's row.
        package func draw(in bounds: CGRect, direction: NSUserInterfaceLayoutDirection, arrow: NSImage?) {
            if let arrow {
                arrow.draw(in: place(CGRect(x: 0, y: (bounds.height - arrow.size.height) / 2, width: arrow.size.width, height: arrow.size.height),
                                     in: bounds, direction: direction))
            }
            let size = words.size()
            let frame = CGRect(x: contextGutter, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            words.draw(at: place(frame, in: bounds, direction: direction).origin)
        }
    }

    /// Measurement of the quote bar, optional state image and line.
    nonisolated package struct QuoteFrames: Equatable {
        /// The rounded rule along the row's leading side.
        package let rule: CGRect
        /// The reserve for a status symbol.
        package let symbol: CGRect?
        /// The single line which truncates inside the remaining column.
        package let sentence: CGRect
    }

    /// The original's text, or a quiet explanation of the state of its read.
    @MainActor
    package struct Quote {
        /// The original's words.
        private let line: String
        /// Typography with the authored treatment for state copy.
        private let font: NSFont
        /// Ink for the line.
        private let ink: NSColor
        /// The leading bar's resolved paint.
        private let rule: NSColor
        /// An optional already-tinted status image.
        private let image: NSImage?

        /// Supplies the reply quote's words, style, and optional read state symbol.
        package init(line: String, font: NSFont, state: Bool, ink: NSColor, rule: NSColor, image: NSImage?) {
            self.line = line
            self.font = state ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
            self.ink = ink
            self.rule = rule
            self.image = image
        }

        /// Computes every frame before painting, from the leading edge in either direction.
        package func measure(in bounds: CGRect, direction: NSUserInterfaceLayoutDirection) -> QuoteFrames {
            let start = quoteWidth + quoteGap
            let symbol = image.map {
                CGRect(x: start, y: (bounds.height - $0.size.height) / 2, width: $0.size.width, height: $0.size.height)
            }
            let column = symbol.map { $0.maxX + iconGap } ?? start
            let height = (line as NSString).size(withAttributes: attributes(direction)).height
            let sentence = CGRect(x: column, y: (bounds.height - height) / 2, width: max(bounds.width - column, 0), height: height)
            let bar = CGRect(x: 0, y: 0, width: quoteWidth, height: bounds.height)
            return QuoteFrames(rule: place(bar, in: bounds, direction: direction),
                               symbol: symbol.map { place($0, in: bounds, direction: direction) },
                               sentence: place(sentence, in: bounds, direction: direction))
        }

        /// Draws the quote from the same frames used to test its mirroring and clip.
        package func draw(in bounds: CGRect, direction: NSUserInterfaceLayoutDirection) {
            let frames = measure(in: bounds, direction: direction)
            rule.setFill()
            NSBezierPath(roundedRect: frames.rule, xRadius: quoteWidth / 2, yRadius: quoteWidth / 2).fill()
            if let symbol = frames.symbol {
                image?.draw(in: symbol)
            }
            (line as NSString).draw(with: frames.sentence, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes(direction))
        }

        /// The original's displayed line remains inside its measured rectangle.
        private func attributes(_ direction: NSUserInterfaceLayoutDirection) -> [NSAttributedString.Key: Any] {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.alignment = direction == .rightToLeft ? .right : .natural
            return [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
        }
    }

    /// Converts a leading-edge rectangle into the view's coordinate space.
    private static func place(_ frame: CGRect, in bounds: CGRect, direction: NSUserInterfaceLayoutDirection) -> CGRect {
        let x = direction == .rightToLeft ? bounds.maxX - frame.maxX : bounds.minX + frame.minX
        return CGRect(x: x, y: bounds.minY + frame.minY, width: frame.width, height: frame.height)
    }
}
