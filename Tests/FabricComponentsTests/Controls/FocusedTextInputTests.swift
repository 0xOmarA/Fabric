import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Plain and secure fields receive the same initial focus binding that drives their chrome.
@MainActor
struct FocusedTextInputTests {
    /// At rest the real editor occupies its slot and uses the unfocused face in every appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func focusedWrapperMountsTheEditorWithRestingChrome(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let bounds = CGSize(width: 80, height: 36)
        let input = FocusedTextInput { focus in
            (focus.wrappedValue ? Color.red : Color.blue).frame(width: bounds.width, height: bounds.height)
        }
        let host = NSHostingView(rootView: input)

        // Act
        let size = host.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: bounds, appearance: appearance) { _ in host })
        let fill = try #require(bitmap.colorAt(x: 30, y: 30)?.usingColorSpace(.sRGB))

        // Assert
        #expect(size == bounds)
        #expect(fill.blueComponent > 0.95 && fill.redComponent < 0.05 && fill.alphaComponent == 1)
    }
}
