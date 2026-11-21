import AppKit
import FabricComponents
import Testing

/// The inline feedback body shares action placement across errors and empty searches.
@MainActor
struct InlineNoticeLineGalleryTests {
    /// An offered action shares the first baseline when it fits and moves below a wrapped sentence otherwise.
    @Test(arguments: [true, false], ComponentGalleryAppearance.allCases)
    func inlineNoticeFitsAtItsActualWidth(marked: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let sentence = NSTextField(wrappingLabelWithString: "No members match your search.")
        let action = NSButton(title: "Clear search", target: nil, action: nil)
        action.sizeToFit()
        let mark = NSView()
        let markSize = CGSize(width: 12, height: 10)
        let line = InlineNoticeLine(sentence: sentence, action: action, marker: marked ? (mark, markSize) : nil) { 15 }

        // Act
        let wide = try #require(ComponentGallery.bitmap(size: CGSize(width: 380, height: 80), appearance: appearance) { _ in line })
        let sharesLine = line.actionBesideSentence
        let sideGap = action.frame.minX - sentence.frame.maxX
        let origin = sentence.frame.minX
        let narrow = try #require(ComponentGallery.bitmap(size: CGSize(width: 160, height: 100), appearance: appearance) { _ in line })

        // Assert
        #expect(wide.pixelsWide == 760 && narrow.pixelsWide == 320)
        #expect(sharesLine && sideGap == 8)
        #expect(origin == (marked ? 13.5 : 0))
        #expect(!line.actionBesideSentence)
        #expect(action.frame.minY - sentence.frame.maxY == 6)
        #expect(line.contentHeight == action.frame.maxY)
        #expect(line.subviews.contains { $0 === mark } == marked)
    }
}
