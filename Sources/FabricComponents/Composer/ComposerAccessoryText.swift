package import AppKit

/// Composes accessory text for the native editor without adding it to the user's draft.
package enum ComposerAccessoryText {
    /// The room's mark in front of its name, if any.
    package enum RoomMark {
        /// The visible number sign for a room anyone can join.
        case number
        /// A decorative image for a restricted room.
        case icon(NSImage?)
        /// A person's name or a room without a mark.
        case none
    }

    /// The placeholder's lock renders at this point size.
    package static let lockSize: CGFloat = 12
    /// The glyph sits one point below the baseline.
    private static let glyphBaseline: CGFloat = -1
    /// Places one standard text gap after the glyph.
    private static let glyphGap = ComposerFieldMetrics.placeholderInset
    /// The link prompt's native one-line address input.
    private static let addressSize = CGSize(width: 280, height: 24)

    /// Supplies the visible input for a composer link prompt.
    package static func addressField(placeholder: String) -> NSTextField {
        let field = NSTextField(frame: CGRect(origin: .zero, size: addressSize))
        field.placeholderString = placeholder
        return field
    }

    /// Plain accessory copy uses the same AppKit font and ink setup at each call.
    package static func plain(_ text: String, font: NSFont, ink: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
    }

    /// Key names add weight without changing the rest of the Return hint.
    package static func hint(_ text: String, font: NSFont, ink: NSColor, emphasis: NSFont, ranges: [NSRange]) -> NSAttributedString {
        let label = NSMutableAttributedString(attributedString: plain(text, font: font, ink: ink))
        for range in ranges { label.addAttribute(.font, value: emphasis, range: range) }
        return label
    }

    /// A decorative hint never adds a separate stop before the live composer.
    package static func hintLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byClipping
        label.alignment = .right
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        return label
    }

    /// Assembles the visible placeholder on the same line as the native editor.
    package static func placeholder(
        lead: String, name: String?, suffix: String?, mark: RoomMark, font: NSFont, ink: NSColor, baseline: CGFloat,
        lineHeight: CGFloat = ComposerFieldMetrics.lineHeight
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byClipping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: ink, .paragraphStyle: paragraph, .baselineOffset: baseline,
        ]
        let text = NSMutableAttributedString(string: lead, attributes: attributes)
        if let name {
            text.append(NSAttributedString(string: " ", attributes: attributes))
            switch mark {
            case .number:
                text.append(hash(ink: ink, attributes: attributes))
            case .icon(let symbol?):
                text.append(glyph(symbol, ink: ink, attributes: attributes))
            case .icon(nil), .none:
                break
            }
            text.append(NSAttributedString(string: name, attributes: attributes))
        }
        if let suffix { text.append(NSAttributedString(string: " " + suffix, attributes: attributes)) }
        return text
    }

    /// Slack's small hash icon: its 20 pt icon box drawn with Slack's negative side margins, on the text's baseline.
    private static func hash(ink: NSColor, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let glyph = SlackComposerGlyph.hashSmall.image(side: 20)
        let margin: CGFloat = 4
        let size = CGSize(width: glyph.size.width - 2 * margin, height: glyph.size.height)
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: size, flipped: false) { @Sendable _ in
            ink.set()
            glyph.draw(in: CGRect(x: -margin, y: 0, width: glyph.size.width, height: glyph.size.height))
            CGRect(origin: .zero, size: size).fill(using: .sourceAtop)
            return true
        }
        // The icon's line box in Slack's placeholder sets it lower than the font's own baseline would.
        attachment.bounds = CGRect(x: 0, y: -glyph.size.height * 0.225, width: size.width, height: size.height)
        let text = NSMutableAttributedString(attachment: attachment)
        text.addAttributes(attributes, range: NSRange(location: 0, length: text.length))
        return text
    }

    /// Colours a placeholder glyph without turning it into an editor attachment or a key target.
    private static func glyph(_ symbol: NSImage, ink: NSColor, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let size = CGSize(width: symbol.size.width + glyphGap, height: symbol.size.height)
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: size, flipped: false) { @Sendable _ in
            ink.set()
            let rect = CGRect(origin: .zero, size: symbol.size)
            symbol.draw(in: rect)
            rect.fill(using: .sourceAtop)
            return true
        }
        attachment.bounds = CGRect(x: 0, y: glyphBaseline, width: size.width, height: size.height)
        let text = NSMutableAttributedString(attachment: attachment)
        text.addAttributes(attributes, range: NSRange(location: 0, length: text.length))
        return text
    }
}
