import AppKit
import FabricComponents
import Testing

/// The C49 reaction preview and plain tip draw the same measured card in each appearance.
@MainActor
struct MessageHoverCardGalleryTests {
    /// A reaction keeps a 64 point tile and puts the removal instruction below the wrap.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aReactionKeepsTheTileAndFitsTheFullReminder(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let sentence = "Tern, Wren and three other people reacted with Party Popper"
        let note = "Click to remove"
        let content = MessageHoverCardContent.reaction(emoji: "🎉", sentence: sentence, names: "Tern, Wren", note: note)
        let face = MessageHoverCardView(content: content, style: Self.style)

        // Act
        let bounds = face.frame.size
        let bitmap = try #require(ComponentGallery.bitmap(size: bounds, appearance: appearance) { _ in face })
        let atTileEdge = Int((bounds.width / 2 - 31) * 2)
        let pastTileEdge = Int((bounds.width / 2 - 33) * 2)
        let centre = (12 + 32) * 2
        let inside = try #require(bitmap.colorAt(x: atTileEdge, y: centre)?.usingColorSpace(.deviceRGB))
        let outside = try #require(bitmap.colorAt(x: pastTileEdge, y: centre)?.usingColorSpace(.deviceRGB))

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "reaction-card-\(appearance)")
        #expect(bounds.width <= 224 && bounds.height > 112)
        #expect(inside.redComponent > 0.8 && outside.redComponent < 0.2)
        #expect(face.content.words == sentence + "\n" + note)
    }

    /// The Add Reaction tip remains a single line with eight-by-five-point padding.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aPlainTipUsesItsOwnMeasuredInsets(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let tip = "Add Reaction"
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let measured = NSAttributedString(string: tip, attributes: [.font: font]).size()

        // Act
        let face = MessageHoverCardView(content: .tip(tip), style: Self.style)
        let bitmap = try #require(ComponentGallery.bitmap(size: face.frame.size, appearance: appearance) { _ in face })

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "plain-reaction-tip-\(appearance)")
        #expect(face.frame.size == CGSize(width: ceil(measured.width) + 16, height: ceil(measured.height) + 10))
        #expect(MessageHoverCardView.TypeRole.emoji.pointSize == 40)
    }

    /// The paint is fixed so the gallery can sample the tile against the panel.
    private static let style = MessageHoverCardView.Style(
        font: { .systemFont(ofSize: $0.pointSize, weight: $0 == .emphasis ? .semibold : .regular) },
        colour: { role in
            switch role {
            case .fill: .black
            case .edge, .tile, .title, .secondary: .white
            }
        })
}
