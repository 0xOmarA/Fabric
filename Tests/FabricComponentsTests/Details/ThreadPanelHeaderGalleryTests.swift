import AppKit
import FabricComponents
import Testing

/// The thread header keeps its title and trailing controls in their measured slots.
@MainActor
struct ThreadPanelHeaderGalleryTests {
    /// The title sits at the leading inset, centred in the row, and ⋮ and close at the trailing inset with their gap; a
    /// panel too narrow for the title beside them gives the title the row's top and the controls its foot.
    @Test(arguments: [112.0, 330.0, 520.0], ComponentGalleryAppearance.allCases)
    func titleAndCloseShareTheTitleRow(width: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let heading = NSTextField(labelWithString: "Thread")
        let colours = DetailsGalleryPictures.palette(appearance)
        heading.textColor = colours.ink
        let more = DetailsGalleryPictures.button("⋯", ink: colours.ink)
        let close = DetailsGalleryPictures.button("×", ink: colours.ink)
        let metrics = ThreadPanelHeaderMetrics(titleRow: 50, leading: 18, trailing: 12, buttonSide: 28, buttonGap: 4)
        let header = ThreadPanelHeader(metrics: metrics, heading: heading, more: more, close: close)
        let size = CGSize(width: width, height: 51)
        let narrow = width == 112

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            header.frame.size = size
            header.layoutHeader()
            return DetailsGalleryPictures.card(header, size: size, appearance: appearance)
        })

        try DetailsGalleryPictures.write(bitmap, named: "thread-heading-\(Int(width))", appearance: appearance)

        // Assert
        #expect(bitmap.pixelsHigh == 102)
        #expect(close.frame == CGRect(x: width - 40, y: narrow ? 22 : 11, width: 28, height: 28))
        #expect(close.frame.minX - more.frame.maxX == 4)
        #expect(heading.frame.minX == 18)
        #expect(heading.frame.minY == (narrow ? 0 : ((50 - heading.fittingSize.height) / 2).rounded()))
        #expect(narrow || heading.frame.width >= heading.fittingSize.width)
        #expect(narrow || heading.frame.maxX <= more.frame.minX - 8)
    }
}
