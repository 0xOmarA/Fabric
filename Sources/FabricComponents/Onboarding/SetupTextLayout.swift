package import AppKit

/// Drawing and fitting of the setup title and its inline label images.
@MainActor
package enum SetupTextLayout {
    /// Retains the largest title that fits the measured column and line limit.
    package static func fittedTitle(
        _ text: String, attributes full: [NSAttributedString.Key: Any], width: CGFloat, step: Bool = false
    ) -> NSAttributedString {
        guard let font = full[.font] as? NSFont else {
            return NSAttributedString(string: text, attributes: full)
        }
        // Give successive steps the same type scale. Fitting each headline independently
        // can move the permission buttons by a full line just as the user clicks again.
        let scale = step ? min(1, width / SetupPageMetrics.stepColumnWidth) : 1
        var size = max(SetupTextMetrics.minimumTitleSize, (font.pointSize * scale).rounded(.down))
        var attributes = scale == 1 ? full : scaled(full, by: size / font.pointSize)
        while size > SetupTextMetrics.minimumTitleSize, !fits(text, attributes, width: width, lines: SetupTextMetrics.titleLineLimit) {
            size -= 1
            attributes = scaled(full, by: size / font.pointSize)
        }
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// Whether `text` in `attributes`, drawn as the title's label draws it (`SetupFormLabel`, whose cell pads the text),
    /// fits `width` in at most `lines` lines with no word wider than the width.
    private static func fits(_ text: String, _ attributes: [NSAttributedString.Key: Any], width: CGFloat, lines: Int) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.allSatisfy({ SetupFormLabel(text: NSAttributedString(string: String($0), attributes: attributes), lines: 1).unwrappedWidth <= width }) else {
            return false
        }
        let line = SetupFormLabel(text: NSAttributedString(string: "X", attributes: attributes), lines: 1).height(forColumnWidth: width)
        let whole = SetupFormLabel(text: NSAttributedString(string: text, attributes: attributes)).height(forColumnWidth: width)
        return whole <= line * CGFloat(lines) + 0.5
    }

    /// `attributes` with the font, line height and tracking scaled by `factor`.
    private static func scaled(_ attributes: [NSAttributedString.Key: Any], by factor: CGFloat) -> [NSAttributedString.Key: Any] {
        var attributes = attributes
        if let font = attributes[.font] as? NSFont {
            attributes[.font] = NSFont(descriptor: font.fontDescriptor, size: (font.pointSize * factor).rounded()) ?? font
        }
        if let paragraph = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
            paragraph.minimumLineHeight = (paragraph.minimumLineHeight * factor).rounded()
            paragraph.maximumLineHeight = (paragraph.maximumLineHeight * factor).rounded()
            attributes[.paragraphStyle] = paragraph
        }
        if let kern = attributes[.kern] as? NSNumber {
            attributes[.kern] = kern.doubleValue * Double(factor)
        }
        return attributes
    }

    /// Draws a supplied template glyph on the same baseline as the native body text.
    package static func inlineGlyph(_ image: NSImage, ink: NSColor, font: NSFont) -> NSAttributedString {
        let attachment = NSTextAttachment()
        let tinted = image.copy() as? NSImage ?? image
        tinted.isTemplate = true
        attachment.image = tinted
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
        let string = NSMutableAttributedString(attachment: attachment)
        string.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: string.length))
        return string
    }
}
