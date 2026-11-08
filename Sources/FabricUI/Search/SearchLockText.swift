package import AppKit

/// A private room's name in search's words with Slack's padlock drawn before it (DESIGN.md 3.6.2, 3.6.3): the field's
/// scoped placeholder and trailing label, the results' scope segment and a thread's context line name a private room
/// as the sidebar and the composer's placeholder do, never with `#`.
///
/// ```swift
/// field.placeholderAttributedString = SearchLockText.text("Search in Design Review", name: "Design Review", attributes: attributes)
/// ```
@MainActor
package enum SearchLockText {
    /// The space between the padlock's ink and the name: Slack's 5 pt less the name's first side bearing.
    static let gap: CGFloat = 4

    /// `text` in `attributes` with the padlock, in the text's colour and as tall as its capitals, before the last
    /// occurrence of `name`; `text` alone when it does not hold `name`.
    package static func text(_ text: String, name: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let string = NSMutableAttributedString(string: text, attributes: attributes)
        let range = (text as NSString).range(of: name, options: .backwards)
        guard !name.isEmpty, range.location != NSNotFound else {
            return string
        }
        let font = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let ink = attributes[.foregroundColor] as? NSColor ?? FabricColor.color(.bodyText)
        let lock = padlock(capHeight: font.capHeight, ink: ink)
        let attachment = NSTextAttachment()
        attachment.image = lock
        attachment.bounds = CGRect(origin: .zero, size: lock.size)
        let glyph = NSMutableAttributedString(attachment: attachment)
        glyph.addAttributes(attributes, range: NSRange(location: 0, length: glyph.length))
        string.insert(glyph, at: range.location)
        return string
    }

    /// Slack's filled padlock as tall as `capHeight` in `ink`, with `gap` of clear space after it.
    static func padlock(capHeight: CGFloat, ink: NSColor) -> NSImage {
        let lock = DetailsGlyphs.filledLock(height: (capHeight * 1.15).rounded())
        return NSImage(size: CGSize(width: lock.size.width + gap, height: lock.size.height), flipped: false) { _ in
            let rect = CGRect(origin: .zero, size: lock.size)
            lock.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    /// The scope control's segment for a private room: `label` with the padlock before `name`, drawn in `font` as one
    /// template image the control tints, at most `maximumWidth` wide with the name cut at its end, read by VoiceOver as
    /// `label`.
    package static func segmentImage(_ label: String, name: String, font: NSFont, maximumWidth: CGFloat) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: FabricColor.color(.bodyText)]
        let full = text(label, name: name, attributes: attributes)
        let size = full.size()
        let width = min(size.width.rounded(.up), maximumWidth)
        let height = (font.ascender - font.descender).rounded(.up)
        let image = NSImage(size: CGSize(width: width, height: height), flipped: false) { rect in
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let drawn = NSMutableAttributedString(attributedString: full)
            drawn.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: drawn.length))
            drawn.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}
