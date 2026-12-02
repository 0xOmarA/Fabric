import AppKit
import FabricComponents
import Testing

/// The thread header keeps its link and trailing controls in their measured slots.
@MainActor
struct ThreadPanelHeaderGalleryTests {
    /// A narrow panel hides the room and membership mark together and keeps the two native actions apart.
    @Test(arguments: [112.0, 330.0, 520.0], ComponentGalleryAppearance.allCases)
    func roomLinkAndCloseShareTheTitleRow(width: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let heading = NSTextField(labelWithString: "Thread")
        let colours = DetailsGalleryPictures.palette(appearance)
        heading.textColor = colours.ink
        let room = DetailsGalleryPictures.button("Design review", ink: colours.ink)
        let mark = DetailsGlyphs.decorativeView(NSImage(systemSymbolName: "person.2", accessibilityDescription: nil))
        mark.contentTintColor = colours.ink
        let more = DetailsGalleryPictures.button("⋯", ink: colours.ink)
        let close = DetailsGalleryPictures.button("×", ink: colours.ink)
        let metrics = ThreadPanelHeaderMetrics(titleRow: 50, leading: 18, trailing: 11, buttonSide: 28)
        let header = ThreadPanelHeader(metrics: metrics, heading: heading, room: room, mark: mark, more: more, close: close)
        let size = CGSize(width: width, height: 51)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            header.frame.size = size
            header.layoutHeader(titleInkEnd: 48, roomInkStart: 0, showsMark: true)
            return DetailsGalleryPictures.card(header, size: size, appearance: appearance)
        })

        try DetailsGalleryPictures.write(bitmap, named: "thread-heading-\(Int(width))", appearance: appearance)

        // Assert
        #expect(bitmap.pixelsHigh == 102)
        #expect(close.frame == CGRect(x: width - 39, y: width == 112 ? 22 : 11, width: 28, height: 28))
        #expect(heading.frame.width >= heading.fittingSize.width)
        #expect(!heading.isHidden)
        #expect(close.frame.minX - more.frame.maxX == 8)
        #expect(heading.frame.minX == 18)
        #expect(mark.isHidden == (width == 112))
        #expect(room.isHidden == mark.isHidden)
        if !room.isHidden {
            #expect(room.frame.minX - mark.frame.maxX == 4)
            #expect(room.frame.maxX <= more.frame.minX - 8)
            let baseline = heading.frame.minY + heading.firstBaselineOffsetFromTop
            #expect(abs(room.frame.minY + room.firstBaselineOffsetFromTop - baseline) <= 0.5)
        }
    }
}
