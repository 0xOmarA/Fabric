import AppKit
import FabricComponents
import Testing

/// The compact poll's independently scrolling choices in every display appearance.
@MainActor
struct ComposerPollCritiqueGalleryTests {
    /// Twenty measured choices keep a scrollable document inside the available card.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func maximumPollKeepsEveryChoiceAndBoundsTheViewport(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let list = ComposerPollChoiceList()
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 165))
        host.addSubview(list)

        // Act
        let viewport = ComposerPollChoiceList.viewportHeight(fields: 20, target: 16, available: 200)
        let standardViewport = ComposerPollChoiceList.viewportHeight(fields: 20, target: 164.8, available: 400)
        list.place(width: 320, bandHeight: 43 + viewport, fields: 20)
        let bitmap = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })

        // Assert
        #expect(bitmap.pixelsHigh == 330)
        #expect(list.frame == CGRect(x: 0, y: 36, width: 320, height: 32))
        #expect(list.choices.frame.height == 754)
        #expect(standardViewport == 164)
        #expect(list.hasVerticalScroller)
    }
}
