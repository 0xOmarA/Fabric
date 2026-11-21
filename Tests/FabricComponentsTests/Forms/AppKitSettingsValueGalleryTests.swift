import AppKit
import FabricComponents
import Testing

/// A policy value, including a mixed value, keeps the same compact geometry under the Permissions heading.
@MainActor
struct AppKitSettingsValueGalleryTests {
    /// The title and value share one 28 pt row, with the trailing value flush to the card inset.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func policyTitleAndValueShareOneLine(appearance: ComponentGalleryAppearance, mixed: Bool) throws {
        // Arrange
        let row = NSView()
        let title = NSTextField(labelWithString: "Change Name and Photo")
        let role = NSTextField(labelWithString: mixed ? "Mixed" : "Moderators")
        title.translatesAutoresizingMaskIntoConstraints = false
        role.translatesAutoresizingMaskIntoConstraints = false
        AppKitSettingsValueLayout.install(in: row, title: title, trailing: role, inset: 20)
        row.widthAnchor.constraint(equalToConstant: 352).isActive = true

        // Act
        let fits = row.fittingSize
        let image = try #require(ComponentGallery.bitmap(size: fits, appearance: appearance) { _ in row })

        // Assert
        #expect(fits == CGSize(width: 352, height: 28) && image.pixelsHigh == 56)
        #expect(title.frame.midY == role.frame.midY && title.frame.minX == 20)
        #expect(role.frame.maxX == 332 && role.frame.minX >= title.frame.maxX + 12)
    }
}
