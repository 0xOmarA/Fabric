import AppKit
import FabricComponents
import Testing

/// Setup's title and inline glyph preserve their measured type as the column narrows.
@MainActor
struct SetupTypeGalleryTests {
    /// The title keeps the full size in a wide sheet and steps down, without losing any text, in a narrow one.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func titleStepsDownOnlyWhereItNeedsTo(_ appearance: ComponentGalleryAppearance) {
        // Arrange
        let words = "Sign in to example.org"
        let normal: CGFloat = 48
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: normal)]

        // Act
        let wide = SetupTextLayout.fittedTitle(words, attributes: attrs, width: 600)
        let narrow = SetupTextLayout.fittedTitle(words, attributes: attrs, width: 180)
        let wideFont = lastAttribute(.font, in: wide) as? NSFont
        let narrowFont = lastAttribute(.font, in: narrow) as? NSFont
        let label = SetupFormLabel(text: narrow, lines: 2)
        let bitmap = ComponentGallery.bitmap(
            size: CGSize(width: 180, height: label.height(forColumnWidth: 180)), appearance: appearance) { _ in label }

        // Assert
        #expect(bitmap != nil)
        #expect(wide.string == words && narrow.string == words)
        #expect(wideFont?.pointSize == normal)
        #expect((16..<48).contains(narrowFont?.pointSize ?? 0))
    }

    /// The symbol sits on the body line's cap height and remains a template.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func inlineGlyphUsesTheBodyBaseline(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 18)
        let image = NSImage(size: CGSize(width: 12, height: 10))
        let expectedBaselineOffset = (font.capHeight - image.size.height) / 2

        // Act
        let line = SetupTextLayout.inlineGlyph(image, ink: .secondaryLabelColor, font: font)
        let attachment = try #require(lastAttribute(.attachment, in: line) as? NSTextAttachment)
        let view = SetupFormLabel(text: line)
        let bitmap = ComponentGallery.bitmap(size: CGSize(width: 24, height: 24), appearance: appearance) { _ in view }

        // Assert
        #expect(bitmap != nil)
        #expect(attachment.bounds == CGRect(x: 0, y: expectedBaselineOffset, width: 12, height: 10))
        #expect(attachment.image?.isTemplate == true)
        #expect(lastAttribute(.foregroundColor, in: line) as? NSColor == .secondaryLabelColor)
    }

    /// Reads the final character's attribute without asking for the effective range.
    private func lastAttribute(_ key: NSAttributedString.Key, in text: NSAttributedString) -> Any? {
        guard text.length > 0 else {
            return nil
        }
        var value: Any?
        text.enumerateAttribute(key, in: NSRange(location: text.length - 1, length: 1)) { attribute, _, _ in
            value = attribute
        }
        return value
    }
}
