import AppKit
import FabricComponents
import Testing

/// Message adornments share the same measured stripe and ring in either locale direction.
@MainActor
struct MessageRowMarkGalleryTests {
    /// The ring and both stripes are aligned to the row, and leave its native input reachable.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func theSelectionAndNavigationMarksKeepTheirAuthoredWidths(appearance: ComponentGalleryAppearance, mirrored: Bool) throws {
        // Arrange
        let row = CGRect(x: 0, y: 0, width: 360, height: 60)
        let direction: NSUserInterfaceLayoutDirection = mirrored ? .rightToLeft : .leftToRight
        let selection = MessageRowMark(.selection)
        let navigation = MessageRowMark(.navigation)
        let outline = MessageRowMark(.focus)
        let host = NSView(frame: row)

        // Act
        let marks = [selection, navigation, outline]
        for mark in marks {
            mark.isHidden = false
            mark.frame = mark.frame(in: row, direction: direction)
            host.addSubview(mark)
        }
        selection.paint(.systemBlue)
        navigation.paint(.systemPurple)
        outline.paint(.systemBlue)
        let bitmap = try #require(ComponentGallery.bitmap(size: row.size, appearance: appearance) { _ in host })

        // Assert
        #expect(selection.frame == CGRect(x: mirrored ? 358 : 0, y: 0, width: 2, height: 60))
        #expect(navigation.frame == CGRect(x: mirrored ? 357 : 0, y: 0, width: 3, height: 60))
        #expect(outline.frame == CGRect(x: 2, y: 2, width: 356, height: 56))
        #expect(outline.layer?.borderWidth == 2 && outline.layer?.cornerRadius == 6)
        let receivesNothing = marks.allSatisfy { $0.hitTest(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) == nil }
        #expect(receivesNothing && bitmap.pixelsWide == 720)
    }
}
