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
        FormGalleryBackdrop.show(behind: row, appearance: appearance)
        let image = try #require(ComponentGallery.bitmap(size: fits, appearance: appearance) { _ in row })
        try FrameGalleryPicture.write(image, named: "policy-value-\(appearance)-\(mixed ? "mixed" : "moderators")")

        // Assert
        #expect(fits == CGSize(width: 352, height: 28) && image.pixelsHigh == 56)
        let leading = title.alignmentRect(forFrame: title.frame)
        let trailing = role.alignmentRect(forFrame: role.frame)
        #expect(abs(leading.midY - trailing.midY) <= 0.5 && abs(leading.minX - 20) <= 0.5)
        #expect(abs(trailing.maxX - 332) <= 0.5 && trailing.minX - leading.maxX >= 11.5)
    }
}
