import AppKit
import FabricComponents
import Testing

/// Settings' compact Roles and Banned People keep separate, measured variants of one person row.
@MainActor
struct AppKitSettingsPersonGalleryTests {
    /// The 20 pt pill and portrait fit a 36 pt role row. A moderation row has its own 28 pt portrait and 52 pt pitch.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func roleAndModerationUseTheirMeasuredPitch(appearance: ComponentGalleryAppearance, role: Bool) throws {
        // Arrange
        let variant: AppKitSettingsPersonLayout.Variant = role ? .role : .moderation
        let row = NSView()
        let image = NSView()
        image.translatesAutoresizingMaskIntoConstraints = false
        let words = NSTextField(labelWithString: "Member")
        words.translatesAutoresizingMaskIntoConstraints = false
        let badge = AppKitSettingsPersonLayout.roleBadge("Creator", font: .systemFont(ofSize: 12, weight: .semibold)) { _ in
            CountBadgeColours(fill: .controlBackgroundColor, ink: .labelColor)
        }
        let accessory = role ? badge : nil
        let width: CGFloat = 340
        let height: CGFloat = role ? 36 : 52
        AppKitSettingsPersonLayout.install(in: row, variant: variant, portrait: image, words: words, accessory: accessory, inset: 20)
        row.widthAnchor.constraint(equalToConstant: width).isActive = true

        // Act
        let fitted = row.fittingSize
        FormGalleryBackdrop.show(behind: row, appearance: appearance)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: width, height: height), appearance: appearance) { _ in row })
        try FrameGalleryPicture.write(bitmap, named: "settings-person-\(appearance)-\(role ? "role" : "moderation")")

        // Assert
        #expect(fitted.height == height && bitmap.pixelsHigh == Int(height * 2))
        #expect(image.frame.width == (role ? 20 : 28) && image.frame.minX == 20)
        let wordsBounds = words.alignmentRect(forFrame: words.frame)
        #expect(abs(wordsBounds.minX - image.frame.maxX - 12) <= 0.5)
        if role {
            #expect(badge.frame.height == 20 && badge.frame.maxX == width - 20)
        } else {
            #expect(!row.subviews.contains { $0 === badge })
        }
    }
}
