import AppKit
import FabricComponents
@testable import FabricUI
import Testing

/// Sign-in provider image geometry in the production button.
@MainActor
struct SetupProviderGalleryTests {
    /// The server method has a 16 pt tile with 8 pt of transparent space before the title.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func serverMethodUsesA16PointTileAnd8PointGap(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let provider = SetupMethod("Continue with example.org", image: .serverTile(SetupServer(name: "example.org")), action: .continueWithOAuth)
        let button = SetupMethodButton(method: provider, contrast: appearance.increasedContrast ? .increased : .standard, width: 400)

        // Act
        let pixels = ComponentGallery.bitmap(size: CGSize(width: 400, height: 44), appearance: appearance) { _ in button }
        let image = try #require(button.image)
        let measuredExtra = SetupMethodButton.contentWidth(of: provider, size: 18, image: true)
            - SetupMethodButton.contentWidth(of: provider, size: 18, image: false)

        // Assert
        #expect(pixels != nil)
        #expect(image.size == CGSize(width: 24, height: 16))
        #expect(measuredExtra == 24)
    }
}
