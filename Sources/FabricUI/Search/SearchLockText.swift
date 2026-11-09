package import AppKit

/// A private room's name in search's words with Slack's padlock drawn before it (DESIGN.md 3.6.2, 3.6.3): the field's
/// scoped placeholder and trailing label, the results' scope chip and a thread's context line name a private room as
/// the sidebar and the composer's placeholder do, never with `#`, and with the same outline `lock` they draw.
///
/// ```swift
/// field.placeholderAttributedString = SearchLockText.text("Search in Design Review", name: "Design Review", attributes: attributes)
/// ```
@MainActor
package enum SearchLockText {
    /// The space between the padlock's ink and the name: Slack's 5 pt less the name's first side bearing.
    static let gap: CGFloat = 4
    /// The padlock's point size against the words': between the composer placeholder's 12 pt lock beside its 15 pt words
    /// and the sidebar's larger one, so the lock is as tall as the capitals.
    static let symbolScale: CGFloat = 0.85

    /// `text` in `attributes` with the padlock, in the text's colour, before the last occurrence of `name`; `text` alone
    /// when it does not hold `name`.
    package static func text(_ text: String, name: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let string = NSMutableAttributedString(string: text, attributes: attributes)
        let range = (text as NSString).range(of: name, options: .backwards)
        guard !name.isEmpty, range.location != NSNotFound else {
            return string
        }
        let font = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let ink = attributes[.foregroundColor] as? NSColor ?? FabricColor.color(.bodyText)
        guard let lock = padlock(font: font, ink: ink) else {
            return string
        }
        let attachment = NSTextAttachment()
        attachment.image = lock
        // The lock's ink centred on the capitals, as the sidebar centres it on its names.
        attachment.bounds = CGRect(x: 0, y: ((font.capHeight - lock.size.height) / 2).rounded(), width: lock.size.width, height: lock.size.height)
        let glyph = NSMutableAttributedString(attachment: attachment)
        glyph.addAttributes(attributes, range: NSRange(location: 0, length: glyph.length))
        string.insert(glyph, at: range.location)
        return string
    }

    /// The outline `lock` sized for `font`, its ink replaced by `ink` (so a translucent ink stays as translucent as the
    /// words it sits among), with `gap` of clear space after it.
    static func padlock(font: NSFont, ink: NSColor) -> NSImage? {
        let size = ((font.pointSize * symbolScale) * 2).rounded() / 2
        guard let lock = FabricSymbol.image(SymbolUse(.lock, size)) else {
            return nil
        }
        let image = NSImage(size: CGSize(width: lock.size.width + gap, height: lock.size.height), flipped: false) { _ in
            let rect = CGRect(origin: .zero, size: lock.size)
            lock.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceIn)
            return true
        }
        image.accessibilityDescription = nil
        return image
    }
}
