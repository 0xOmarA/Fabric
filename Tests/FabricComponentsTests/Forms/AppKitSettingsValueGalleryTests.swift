import AppKit
@testable import FabricComponents
import Testing

/// A policy value, including a mixed value, keeps the same compact geometry under the Permissions heading.
@MainActor
struct AppKitSettingsValueGalleryTests {
    /// Both children keep their edge clearance when either one needs more than a single line.
    @Test(arguments: [false, true])
    func tallerChildExpandsPair(tallTitle: Bool) {
        // Arrange
        let row = NSView()
        let title = NSTextField(labelWithString: "Policy")
        let value = NSTextField(labelWithString: "Moderators")
        title.translatesAutoresizingMaskIntoConstraints = false
        value.translatesAutoresizingMaskIntoConstraints = false
        let tall = tallTitle ? title : value
        tall.heightAnchor.constraint(equalToConstant: 52).isActive = true
        AppKitSettingsValueLayout.install(in: row, title: title, trailing: value)
        row.widthAnchor.constraint(equalToConstant: 240).isActive = true

        // Act
        row.setFrameSize(row.fittingSize)
        row.layoutSubtreeIfNeeded()

        // Assert
        let content = tall.alignmentRect(forFrame: tall.frame)
        #expect(abs(content.minY - row.bounds.minY - 4) <= 0.5)
        #expect(abs(row.bounds.maxY - content.maxY - 4) <= 0.5)
    }
}
