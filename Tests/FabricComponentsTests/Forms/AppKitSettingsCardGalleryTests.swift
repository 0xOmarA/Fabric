import AppKit
import FabricComponents
import Testing

/// Named administration cards keep a shared geometry with or without an adjacent status line.
@MainActor
struct AppKitSettingsCardGalleryTests {
    /// A pending or read-back detail sits below the same card and uses its full width.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func statusFollowsTheCardInItsOwnSlot(appearance: ComponentGalleryAppearance, hasStatus: Bool) throws {
        // Arrange
        let title = NSTextField(labelWithString: "Permissions")
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.heightAnchor.constraint(equalToConstant: 54).isActive = true
        let status = NSTextField(labelWithString: "Fabric couldn't read these settings.")
        let stack = AppKitSettingsCardSection.make(title: title, card: card, footer: hasStatus ? status : nil)

        // Act
        let height = stack.fittingSize.height
        let size = CGSize(width: 496, height: height)
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in stack })
        let titleRect = title.alignmentRect(forFrame: title.frame)
        let statusRect = status.alignmentRect(forFrame: status.frame)
        let titleGap = stack.isFlipped ? card.frame.minY - titleRect.maxY : titleRect.minY - card.frame.maxY
        let footerGap = stack.isFlipped ? statusRect.minY - card.frame.maxY : card.frame.minY - statusRect.maxY

        // Assert
        #expect(stack.arrangedSubviews.count == (hasStatus ? 3 : 2))
        #expect(card.frame.width == 496 && titleGap == 8)
        #expect(!hasStatus || footerGap == 8)
        #expect(AppKitSettingsCardSection.loadingGrace == .milliseconds(150))
    }
}
