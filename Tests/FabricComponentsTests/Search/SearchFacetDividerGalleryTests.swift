import AppKit
import FabricComponents
import Testing

/// The facet group boundary paints a hairline only when both neighbours can be on its line.
@MainActor
struct SearchFacetDividerGalleryTests {
    /// One point changes the fit and removes the divider cleanly when the next toggle wraps.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func onlyInlineFilterGroupsHaveTheMeasuredDivider(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let view = SearchFilterDividerView(stroke: 1) { _ in .systemBlue }
        let fitted = view.fits(after: 180, before: 103, gap: 8, lineEnd: 300)
        let wraps = view.fits(after: 180, before: 104, gap: 8, lineEnd: 300)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 310, height: 66), appearance: appearance) { _ in
            let panel = NSView()
            if fitted {
                view.frame = CGRect(x: 188, y: 36, width: 1, height: 20)
                panel.addSubview(view)
            }
            for (x, y, words) in [(10, 37, "In rooms"), (198, 37, "Mentions me"), (10, 12, "Mentions me")] {
                let label = NSTextField(labelWithString: words)
                label.frame = CGRect(x: x, y: y, width: 106, height: 19)
                panel.addSubview(label)
            }
            return panel
        })
        try FrameGalleryPicture.write(bitmap, named: "facet-filter-divider-\(appearance)")

        // Assert
        #expect(fitted)
        #expect(!wraps)
        #expect(bitmap.colorAt(x: 376, y: 36)?.alphaComponent == 1)
        #expect(bitmap.colorAt(x: 376, y: 96)?.alphaComponent == 0)
    }
}
