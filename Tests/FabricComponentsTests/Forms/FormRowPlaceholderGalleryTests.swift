import AppKit
import FabricComponents
import SwiftUI
import Testing

/// A loading list row's placeholder bar (C-282).
@MainActor
struct FormRowPlaceholderGalleryTests {
    /// The bar has the device list's long-bar measure and draws in the ink it is given.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func thePlaceholderDrawsItsBar(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let host = NSHostingView(rootView: FormRowPlaceholder(ink: Color(red: 1, green: 0, blue: 0)))
        let size = host.fittingSize

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        let middle = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))

        // Assert
        #expect(size.width > size.height * 4 && size.height > 0)
        #expect(middle.redComponent > 0.8 && middle.greenComponent < 0.3)
    }
}
