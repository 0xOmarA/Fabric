import AppKit
import FabricComponents
import Testing

/// The native glass heading on the profile and the pages it pushes.
@MainActor
struct ProfilePaneHeadingGalleryTests {
    /// A pushed title moves past its Back button while Close stays in the same glass circle.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func profileTitleKeepsRoomForItsAvailableNavigation(pushed: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = NSTextField(labelWithString: "")
        let back = NSButton()
        let close = NSButton()
        let header = ProfilePaneHeading(heading: title, back: back, close: close)
        let size = CGSize(width: 370, height: 44)

        // Act
        header.showTitle(pushed ? "Shared conversations" : "Profile", canGoBack: pushed)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in header })
        let closeTarget = close.convert(close.bounds, to: header)

        // Assert
        #expect(bitmap.pixelsHigh == 88)
        #expect(closeTarget == CGRect(x: 330, y: 8, width: 28, height: 28))
        #expect(back.isHidden != pushed)
        #expect(title.frame.minX == (pushed ? 40 : 14))
        #expect(abs(title.frame.midY - 22) < 0.5)
        #expect(title.frame.maxX <= closeTarget.minX - 16)
    }
}
