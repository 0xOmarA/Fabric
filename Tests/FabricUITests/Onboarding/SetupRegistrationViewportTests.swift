import AppKit
import FabricComponents
@testable import FabricUI
import Testing

/// The short registration page keeps both native actions visible above the bottom edge.
@MainActor
struct SetupRegistrationViewportTests {
    /// At the cropped reference height the registration buttons stay fully visible, and the same buttons return to the column at full size.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func shortRegistrationKeepsBothActionsInView(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let page = SetupPages.createAccountPage(server: SetupServer(name: "example.org"), problem: nil, busy: false, context: SetupContext())
        let options = DisplayOptions(contrast: appearance.increasedContrast ? .increased : .standard, motion: .reduced)
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(options))

        // Act
        let narrow = ComponentGallery.bitmap(size: CGSize(width: 600, height: 490), appearance: appearance) { _ in view }
        let primary = try #require(view.trailingButton)
        let back = try #require(view.leadingButton)
        let shortPrimary = view.convert(primary.bounds, from: primary)
        let shortBack = view.convert(back.bounds, from: back)
        let shortFrame = view.bounds
        let scroll = try #require(view.scrollView)
        let scrollBottom = scroll.frame.maxY
        let full = ComponentGallery.bitmap(size: CGSize(width: 1280, height: 800), appearance: appearance) { _ in view }

        // Assert
        #expect(narrow != nil && full != nil)
        #expect(shortPrimary.width == 400 && shortPrimary.height == 44)
        #expect(shortFrame.contains(shortPrimary) && shortFrame.contains(shortBack))
        #expect(scrollBottom <= shortPrimary.minY && shortBack.minY >= shortPrimary.maxY)
        #expect(view.scrollView == nil)
        #expect(view.trailingButton === primary && view.leadingButton === back)
        #expect(primary.isDescendant(of: view.column) && back.isDescendant(of: view.column))
    }
}
