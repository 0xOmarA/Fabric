import AppKit
import FabricComponents
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// Exercises the AppKit form plate and its native one-line and multiline editor placements.
@MainActor
@Suite(.scratchDirectory)
struct AppKitFormSurfaceGalleryTests {
    /// The three-line field keeps 72 pt for the native editor and a continuous edge in each appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func multilineEditorFitsInsideItsPlate(appearance: ComponentGalleryAppearance, focused: Bool) throws {
        // Arrange
        let surface = AppKitFormSurface(radius: TextFieldChromeVariant.radius) { _ in
            (.textBackgroundColor, .secondaryLabelColor, .controlAccentColor)
        }
        let field = NSTextField(wrappingLabelWithString: "Planning for creative sessions and next month's activities and review.")
        AppKitFormLayout.installField(
            in: surface, field: field, placeholder: "Room topic", font: .systemFont(ofSize: 18),
            textColour: .labelColor, placeholderColour: .placeholderTextColor, icon: nil, lines: 3,
            height: AppKitFormLayout.sheetFieldHeight
        )
        surface.showsFocusHalo = focused
        let width = surface.widthAnchor.constraint(equalToConstant: 320)
        width.isActive = true
        let size = surface.frame(forAlignmentRect: CGRect(x: 0, y: 0, width: 320, height: 92)).size

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in surface })
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let name = "fabric-forms-2-field-\(appearance)-\(focused).png"
        try png.write(to: TestScratch.folder().appending(path: name))

        // Assert
        #expect(surface.alignmentRect(forFrame: surface.frame).height == 92)
        #expect(field.alignmentRect(forFrame: field.frame).height == 72)
        #expect(field.cell?.isScrollable == false)
        #expect(field.cell?.accessibilityLabel() == "Room topic")
        #expect(bitmap.pixelsHigh == Int(size.height * 2))
    }
}
