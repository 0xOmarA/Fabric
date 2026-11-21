import AppKit
import FabricComponents
import Testing

/// The inline room and profile marks share AppKit's text baseline and reserve their measured space.
@MainActor
struct DetailsInlineTextGalleryTests {
    /// Plain, channel and private values retain their title while the lock reserves its trailing clearance.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func conversationValueKeepsItsInlinePrefix(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 15)
        let text = "Design Review"
        let named = DetailsValueText.make(text, font: font, ink: .labelColor)
        let channel = DetailsValueText.make(text, prefix: .number, font: font, ink: .labelColor)
        let locked = DetailsValueText.make(text, prefix: .lock, font: font, ink: .labelColor)
        let field = NSTextField(labelWithString: "")
        field.attributedStringValue = locked

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 220, height: 28), appearance: appearance) { _ in field })
        let lock = Self.attribute(.attachment, in: locked, at: 0) as? NSTextAttachment
        let kern = Self.attribute(.kern, in: channel, at: 0) as? CGFloat

        // Assert
        #expect(named.string == text)
        #expect(channel.string == "#\u{2009}Design Review")
        #expect(kern == 2)
        #expect(locked.string.hasSuffix(text))
        #expect(lock?.bounds.size == CGSize(width: 14.5, height: 12))
        #expect(bitmap.pixelsHigh == 56)
    }

    /// The full and compact names use the same optional marks without losing a suffix or reserving empty space.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func personNameKeepsAvailableMarksInOrder(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.boldSystemFont(ofSize: 15)
        let seal = DetailsGlyphs.clock(side: 13)
        let dot = DetailsGlyphs.clock(side: 9)
        let plain = ProfileIdentityName.text("Mara", font: font, ink: .labelColor, marks: [])
        let line = ProfileIdentityName.text("Mara", suffix: "(you)", font: font, ink: .labelColor, marks: [
            .init(image: seal, bounds: CGRect(x: 0, y: -2, width: 13, height: 13), separated: true, ink: .systemBlue),
            .init(image: dot, bounds: CGRect(x: 0, y: 3.25, width: 15, height: 9)),
        ])
        let label = NSTextField(labelWithString: "")
        label.attributedStringValue = line

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 220, height: 28), appearance: appearance) { _ in label })
        let first = Self.attribute(.attachment, in: line, at: line.length - 2) as? NSTextAttachment
        let last = Self.attribute(.attachment, in: line, at: line.length - 1) as? NSTextAttachment

        // Assert
        #expect(plain.string == "Mara")
        #expect(line.string.dropLast(2) == "Mara (you) ")
        #expect(first?.image === seal && first?.bounds.minY == -2)
        #expect(last?.image === dot && last?.bounds.width == 15)
        #expect(bitmap.pixelsWide == 440)
    }

    /// Reads an attribute without asking AppKit to write through its optional range pointer.
    private static func attribute(_ key: NSAttributedString.Key, in text: NSAttributedString, at index: Int) -> Any? {
        unsafe text.attribute(key, at: index, effectiveRange: nil)
    }
}
