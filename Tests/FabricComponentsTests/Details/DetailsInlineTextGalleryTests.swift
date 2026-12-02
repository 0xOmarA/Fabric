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
        let lock = try AttributedString(locked, including: \.appKit).runs.first?.appKit.attachment
        let kern = try AttributedString(channel, including: \.appKit).runs.first?.appKit.kern

        // Assert
        #expect(named.string == text)
        #expect(channel.string == "#\u{2009}Design Review")
        #expect(kern == 2)
        #expect(locked.string.hasSuffix(text))
        #expect(lock.map { $0.bounds.width > 0 && $0.bounds.height <= 18 } == true)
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
        let marks = try AttributedString(line, including: \.appKit).runs.compactMap { $0.appKit.attachment }
        let first = marks.first
        let last = marks.dropFirst().first

        // Assert
        #expect(plain.string == "Mara")
        #expect(line.string.dropLast(2) == "Mara (you) ")
        #expect(first?.image === seal && first?.bounds.minY == -2)
        #expect(last?.image === dot && last?.bounds.width == 15)
        #expect(bitmap.pixelsWide == 440)
    }
}
