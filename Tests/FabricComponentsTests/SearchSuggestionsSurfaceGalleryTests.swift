import AppKit
import FabricComponents
import Testing

/// The expanded field's material and measured slots stay in the same surface at every appearance.
@MainActor
struct SearchSuggestionsSurfaceGalleryTests {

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
