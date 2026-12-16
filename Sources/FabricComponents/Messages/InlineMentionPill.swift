package import AppKit
internal import Synchronization

/// The rounded shape of a named mention, shared by transcript decorations and the Mentions excerpt.
package enum InlineMentionPill {
    /// The measured inline corner radius.
    nonisolated private static let radius: CGFloat = 3
    /// The horizontal space around a word in the pill.
    nonisolated private static let inset: CGFloat = 2

    /// Paints the body with the caller's resolved fill.
    nonisolated package static func fill(in rect: CGRect) {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// Supplies the same pill as a single inline item to a native wrapping label.
    package static func attachment(text: String, font: NSFont, ink: NSColor, background: NSColor) -> NSTextAttachment {
        // AppKit can redraw a cached image on a different thread.
        let label = Mutex(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink]))
        let words = label.withLock { $0.size() }
        let size = CGSize(width: ceil(words.width) + 2 * inset, height: ceil(font.ascender - font.descender))
        let picture = NSImage(size: size, flipped: false) { @Sendable rect in
            background.setFill()
            fill(in: rect)
            let origin = CGPoint(x: inset, y: (rect.height - words.height) / 2)
            label.withLock { $0.draw(at: origin) }
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = picture
        attachment.bounds = CGRect(x: 0, y: font.descender, width: size.width, height: size.height)
        return attachment
    }
}
