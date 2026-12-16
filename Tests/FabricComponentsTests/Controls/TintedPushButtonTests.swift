import AppKit
import FabricComponents
import FabricTestViews
import Testing

/// The native tinted button keeps the same AppKit target as its palette and availability change.
@MainActor
struct TintedPushButtonTests {
    /// Resolving a new tint updates the actual native bezel without changing the fitted button.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func nativeBezelKeepsItsSizeAndUpdatesItsCurrentTint(appearance: ComponentGalleryAppearance) throws {
        let button = TintedPushButtonView(title: "Try again", size: .large) { _ in .red }
        let size = button.frame.size

        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        let old = button.bezelColor
        button.refreshTint { _ in .blue }
        button.isEnabled = false

        #expect(old == NSColor.red && button.bezelColor == NSColor.blue)
        #expect(button.frame.size == size && button.controlSize == .large && button.bezelStyle == .push)
        #expect(image.pixelsWide >= Int(size.width) && !button.canBecomeKeyView)
    }
}
