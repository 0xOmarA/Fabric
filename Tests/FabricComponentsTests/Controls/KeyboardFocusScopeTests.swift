import AppKit
import FabricComponents
import Testing

/// A compound control owns one stop even when its view contains a native button.
@MainActor
struct KeyboardFocusScopeTests {
    /// A nested button is only traversed when its host presents independent focus stops.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func compoundControlDoesNotExposeItsChildrenAsSeparateStops(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 90, height: 40)
        let ordinary = NSView(frame: CGRect(origin: .zero, size: size))
        let compound = KeyboardFocusScopeView(frame: CGRect(origin: .zero, size: size))
        let button = NSButton(frame: CGRect(x: 10, y: 5, width: 70, height: 30))
        button.title = "Open"
        compound.addSubview(button)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in compound })
        let includesChildren = KeyboardFocusScopeView.includesChildren(of: compound)

        // Assert
        #expect(KeyboardFocusScopeView.includesChildren(of: ordinary))
        #expect(!includesChildren && !KeyboardFocusScopeView.includesChildren(of: button))
        #expect(compound.subviews.contains { $0 === button } && bitmap.pixelsWide == 180)
    }
}
