import AppKit
import Testing

@testable import FabricUI

/// A symbol-only form button (a page's Close ×) shows keyboard focus as a ring around its square, as its text buttons do,
/// never traced around the glyph (N28M-3, N28M-6: the room preview's and the space browser's ×, which take the keyboard
/// when their page opens, were drawn as a heavy blurred blue-grey cross).
@MainActor
struct SymbolButtonFocusTests {
    /// Mistake: AppKit's default mask, the image's own shape, so the focus ring thickens the cross.
    @Test func aSymbolButtonsFocusRingIsItsSquare() throws {
        // Arrange
        let close = FormButton(symbol: SymbolUse(.xmark, 13, .semibold), label: FormsCopy.close, ink: .metaText)
        close.frame = CGRect(x: 0, y: 0, width: 28, height: 28)

        // Act
        let mask = close.focusRingMaskBounds

        // Assert
        #expect(mask == close.bounds, "\(mask) in \(close.bounds)")
    }
}
