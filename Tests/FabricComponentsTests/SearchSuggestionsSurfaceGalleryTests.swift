import AppKit
import FabricComponents
import Testing

/// The expanded field's material and measured slots stay in the same surface at every appearance.
@MainActor
struct SearchSuggestionsSurfaceGalleryTests {
    /// Opaque backing and the 44 pt editor region are visible even when results take more than one screen.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aTypedPanelFitsItsEditorAndPinsHintsAboveTheScrollableOverflow(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let entries = NSView(frame: CGRect(x: 0, y: 0, width: 560, height: 520))
        let footer = NSView()
        let surface = SearchSuggestionsSurface(document: entries, footer: footer) {
            SearchSuggestionsMaterial(fill: .windowBackgroundColor, edge: .separatorColor, shadow: .shadowColor)
        }
        surface.hasQuery = true
        surface.hasFooter = true

        // Act
        let height = surface.fittedHeight(rowsHeight: entries.frame.height, typing: true)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 560, height: height), appearance: appearance) { _ in surface })
        let firstRow = try #require(bitmap.colorAt(x: 300, y: 20))

        // Assert
        #expect(height == 393)
        #expect(surface.scroller.frame.minY == 45)
        #expect(surface.scroller.frame.height == 320)
        #expect(entries.frame.height > surface.scroller.frame.height)
        #expect(footer.frame.minY == surface.scroller.frame.maxY)
        #expect(footer.frame.height == 28)
        #expect(firstRow.alphaComponent == 1)
    }

    /// The body fits sparse rows to content and keeps the full limit when browsing history.
    @Test func aSparsePanelShrinksAndTheStandaloneCatalogueUsesItsOwnLimit() {
        // Arrange
        let footer = NSView()
        let surface = SearchSuggestionsSurface(document: NSView(), footer: footer) {
            SearchSuggestionsMaterial(fill: .windowBackgroundColor, edge: .separatorColor, shadow: .shadowColor)
        }

        // Act
        let sparse = surface.fittedHeight(rowsHeight: 64, typing: true)
        let catalogue = surface.fittedHeight(rowsHeight: 900, typing: false)

        // Assert
        #expect(footer.isHidden)
        #expect(sparse == 64)
        #expect(catalogue == 480)
    }
}
