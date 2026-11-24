package import AppKit

/// Inline text and room marks in a Details value, with the same measured clearance in every row.
@MainActor
package enum DetailsValueText {
    /// The room's leading mark, when its kind is known.
    package enum Prefix {
        /// The channel's number sign.
        case number
        /// The private room's filled lock.
        case lock
    }

    /// The added tracking before the thin space in a channel value.
    private static let numberClearance: CGFloat = 2

    /// Styles the name with its optional prefix. A lock carries its clearance in the inline image box.
    package static func make(_ value: String, prefix: Prefix? = nil, font: NSFont, ink: NSColor) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let line = NSMutableAttributedString()
        switch prefix {
        case .number:
            line.append(NSAttributedString(string: "#", attributes: attributes))
            line.addAttribute(.kern, value: numberClearance, range: NSRange(location: 0, length: 1))
            var nameAttributes = attributes
            nameAttributes[.kern] = 0
            line.append(NSAttributedString(string: "\u{2009}" + value, attributes: nameAttributes))
        case .lock:
            line.append(NSAttributedString(attachment: lockAttachment(ink: ink)))
            line.append(NSAttributedString(string: value, attributes: attributes))
        case nil:
            line.append(NSAttributedString(string: value, attributes: attributes))
        }
        return line
    }

    /// Tints the template's ink and preserves the transparent gap inside its measured box.
    private static func lockAttachment(ink: NSColor) -> NSTextAttachment {
        let lock = DetailsGlyphs.filledLock(height: DetailsGlyphMetrics.valueLock)
        let size = CGSize(width: lock.size.width + DetailsGlyphMetrics.valueLockClearance, height: lock.size.height)
        let tinted = NSImage(size: size, flipped: false) { @Sendable _ in
            let rect = CGRect(origin: .zero, size: lock.size)
            lock.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = tinted
        attachment.bounds = CGRect(origin: .zero, size: size)
        return attachment
    }
}
