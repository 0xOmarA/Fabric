import AppKit
import FabricComponents
import Testing

/// The passive setup label and server monogram use their measured presentation at every appearance.
@MainActor
struct SetupDisplayGalleryTests {
    /// The standalone tile keeps its rounded corners, fills its slot, and names the server.
    @Test(arguments: [16.0, 30.0], ComponentGalleryAppearance.allCases)
    func serverTileKeepsItsSilhouetteAndName(side: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: side, height: side)
        let fill = NSColor(srgbRed: 0.2, green: 0.3, blue: 0.4, alpha: 1)
        let tile = ServerTileView(initial: "E", side: side, label: "example.org", font: { .systemFont(ofSize: $0, weight: .heavy) }) { _ in
            (.white, fill)
        }

        // Act
        let pixels = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in tile })
        let corner = pixels.colorAt(x: 0, y: 0)
        let interior = pixels.colorAt(x: Int(side), y: 2)

        // Assert
        #expect(tile.accessibilityLabel() == "example.org")
        #expect(corner?.alphaComponent == 0)
        #expect(interior?.alphaComponent == 1)
        #expect(tile.frame.size == size)
        if side == 16 {
            #expect(ServerTileMetrics.radius(side: side) == 4)
        }
    }

    /// The fitting measure keeps wrapped words and retains the label's configured line cap.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func setupLabelWrapsWithoutTakingKeyboardFocus(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 18)
        let label = SetupFormLabel(text: NSAttributedString(string: "Choose your example.org account", attributes: [.font: font]), lines: 2)
        let wide = label.unwrappedWidth
        let narrow: CGFloat = 140

        // Act
        let oneLine = label.height(forColumnWidth: wide)
        let wrapped = label.height(forColumnWidth: narrow)
        let pixels = ComponentGallery.bitmap(size: CGSize(width: narrow, height: wrapped), appearance: appearance) { _ in label }

        // Assert
        #expect(pixels != nil)
        #expect(wrapped > oneLine)
        #expect(label.maximumNumberOfLines == 2)
        #expect(!label.acceptsFirstResponder && !label.isEditable)
    }
}
