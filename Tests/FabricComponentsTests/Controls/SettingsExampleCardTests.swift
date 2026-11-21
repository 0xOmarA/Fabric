import AppKit
import FabricComponents
import SwiftUI
import Testing

/// A Settings example must stay inside its card's measured edges and keep room around the live preview.
@MainActor
struct SettingsExampleCardTests {
    /// The caption, padding and bottom spacing contribute to the card's measured height in every appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func previewKeepsRoomForItsCaptionAndContent(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let width: CGFloat = 90
        let card = SettingsExampleCard(maximumWidth: width, fill: .blue, border: .green) {
            Color.red.frame(width: 20, height: 8)
        } content: {
            Color.white.frame(width: 30, height: 13)
        }
        let host = NSHostingView(rootView: card.frame(width: width))
        let expectedHeight: CGFloat = 61

        // Act
        let measured = host.fittingSize
        let bytes = try #require(ComponentGallery.bitmap(size: measured, appearance: appearance) { _ in host })
        let bottom = try #require(bytes.colorAt(x: bytes.pixelsWide / 2, y: bytes.pixelsHigh - 2))
        let face = try #require(bytes.colorAt(x: bytes.pixelsWide / 2, y: bytes.pixelsHigh / 2)?.usingColorSpace(.sRGB))

        // Assert
        #expect(measured == CGSize(width: width, height: expectedHeight))
        #expect(bytes.pixelsWide == 180 && bytes.pixelsHigh == 122)
        #expect(bottom.alphaComponent == 0 && face.blueComponent > 0.95 && face.redComponent < 0.05)
    }
}
