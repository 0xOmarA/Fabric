import AppKit
import FabricComponents
import Testing

/// The mounted reaction faces and Add Reaction control use the row's wrapped geometry.
@MainActor
struct MessageReactionStripGalleryTests {
    /// A narrow strip wraps the add control and preserves both faces when mirrored.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aWrappedStripUsesTheMeasuredFramesInBothDirections(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let width: CGFloat = 118
        let measured = ReactionLayout(
            labels: [.init(emoji: "🎉", count: "12"), .init(emoji: "👍", count: "8")], width: width,
            metrics: ReactionLayoutTests.metrics, emojiFont: ReactionLayoutTests.emojiFont, countFont: ReactionLayoutTests.countFont)
        let strip = MessageReactionStripView(frame: CGRect(x: 0, y: 0, width: width, height: measured.height))
        let faces = zip(measured.pills, [ReactionFaceState.selected, .hovered]).map { ReactionLayoutTests.face(pill: $0.0, state: $0.1) }
        let add = NSButton(title: "+", target: nil, action: nil)
        add.bezelStyle = .accessoryBarAction
        faces.forEach { strip.addSubview($0) }
        strip.addSubview(add)

        // Act
        strip.arrange(faces, add: add, layout: measured, direction: .leftToRight)
        let leading = faces.map(\.frame)
        let slot = add.frame
        try Self.capture(strip, in: appearance, direction: "leading")
        strip.arrange(faces, add: add, layout: measured, direction: .rightToLeft)
        let trailing = faces.map(\.frame)
        try Self.capture(strip, in: appearance, direction: "mirrored")

        // Assert
        #expect(leading == measured.pills.map(\.frame))
        #expect(trailing == leading.map { measured.frame($0, direction: .rightToLeft) })
        #expect(slot.minY > leading[0].minY && slot == measured.addSlot)
        #expect(add.frame == measured.frame(slot, direction: .rightToLeft))
    }

    /// Exports the strip inside a transcript-coloured panel.
    private static func capture(_ strip: MessageReactionStripView, in appearance: ComponentGalleryAppearance, direction: String) throws {
        let size = CGSize(width: strip.frame.width + 16, height: strip.frame.height + 16)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let panel = MessageGalleryPictures.panel(CGRect(origin: .zero, size: size))
            strip.frame.origin = CGPoint(x: 8, y: 8)
            panel.addSubview(strip)
            return panel
        })
        try MessageGalleryPictures.save(bitmap, as: "reaction-strip-\(direction)-\(appearance)")
    }
}
