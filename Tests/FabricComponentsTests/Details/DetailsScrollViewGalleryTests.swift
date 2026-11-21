import AppKit
import FabricComponents
import Testing

/// The details viewport shares width, fitting height and read-only selection policy across its pages.
@MainActor
struct DetailsScrollViewGalleryTests {
    /// A legacy scroller reduces the fitted width and a short document still fills its clip view.
    @Test(arguments: [240.0, 400.0], ComponentGalleryAppearance.allCases)
    func documentFitsTheClipViewWithSelectableText(width: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let label = DetailsSelectableLabel(wrappingLabelWithString: "Selectable details")
        label.isSelectable = true
        let scroll = DetailsScrollView(document: label) { $0 / 2 }
        scroll.scrollerStyle = .legacy
        let size = CGSize(width: width, height: 200)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            scroll.frame.size = size
            scroll.tile()
            return scroll
        })

        // Assert
        #expect(bitmap.pixelsWide == Int(width) * 2)
        #expect(label.frame.width == scroll.contentSize.width)
        #expect(label.frame.height == max(scroll.contentSize.width / 2, scroll.contentSize.height))
        #expect(label.isSelectable && !label.canBecomeKeyView && !scroll.drawsBackground)
    }
}
