import AppKit
import FabricComponents
import Testing

/// The profile panel and person page share their marked identity lines.
@MainActor
struct ProfileIdentityLinesTests {
    /// A larger clock, unequal marked text insets, or the former eight-point gap break the identity block (A6).
    @Test(arguments: [14.0, 20.0], ComponentGalleryAppearance.allCases)
    func clockAndPresenceShareAColumn(inset: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let view = NSView()
        let presence = NSTextField(labelWithString: "Online")
        let time = NSTextField(labelWithString: "5:25 PM local time")
        let leading = CGFloat(inset)
        let markSide = ProfileIdentityLines.presenceSide + 2 * ProfileIdentityLines.presencePathInset
        view.addSubview(presence)
        view.addSubview(time)

        // Act
        let first = ProfileIdentityLines.line(after: 0, inset: leading, width: 300, textHeight: 18, glyphSide: markSide)
        let second = ProfileIdentityLines.line(after: first.bottom, inset: leading, width: 300, textHeight: 18, glyphSide: ProfileIdentityLines.clockSide)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 340, height: second.bottom), appearance: appearance) { _ in
            presence.frame = first.text
            time.frame = second.text
            return view
        })

        // Assert
        #expect(bitmap.pixelsHigh == 104)
        #expect(first.text.minX == leading + 20)
        #expect(first.text.minX == second.text.minX)
        #expect(first.glyph.midX == second.glyph.midX)
        #expect(second.glyph.size == CGSize(width: 12, height: 12))
        #expect(second.text.midY - first.text.midY == 26)
        #expect(first.glyph.insetBy(dx: 1, dy: 1).width == 8)
    }
}
