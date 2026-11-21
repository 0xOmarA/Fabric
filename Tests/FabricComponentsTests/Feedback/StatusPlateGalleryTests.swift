import AppKit
import FabricComponents
import Testing

/// C36's quiet, hovered and pressed disclosure and dismissal controls.
@MainActor
struct StatusPlateGalleryTests {
    /// Both native labels share the same treatment.
    enum Label: CaseIterable, Sendable {
        /// Opens the complete list of status lines.
        case more
        /// Hides one current line.
        case dismiss
    }

    /// The hit target keeps a clear rest face, four-point corners and the measured hover and press alpha.
    @Test(arguments: Label.allCases, ComponentGalleryAppearance.allCases)
    func statusControlsShareTheQuietPlate(_ label: Label, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let image = label == .dismiss ? NSImage(systemSymbolName: "xmark", accessibilityDescription: nil) : nil
        let ink = NSColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: 0.3)
        let button = StatusPlateButton(icon: image, hover: { _ in ink }, iconInk: label == .dismiss ? { _ in .labelColor } : nil)
        button.title = label == .more ? "3 more…" : ""
        button.setAccessibilityLabel(label == .more ? "3 more" : "Dismiss")

        // Act
        let resting = button.layer?.backgroundColor?.alpha
        button.setHovered(true)
        let hovering = button.layer?.backgroundColor?.alpha
        button.highlight(true)
        let pressed = button.layer?.backgroundColor?.alpha
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 80, height: 24), appearance: appearance) { _ in button })
        try FrameGalleryPicture.write(bitmap, named: "health-plate-\(label)-\(appearance)")
        button.highlight(false)
        button.setHovered(false)

        // Assert
        #expect(bitmap.pixelsWide == 160)
        #expect(button.layer?.cornerRadius == 4)
        #expect(resting == 0 && button.layer?.backgroundColor?.alpha == 0)
        #expect(abs((hovering ?? -1) - 0.3) < 0.01 && abs((pressed ?? -1) - 0.6) < 0.01)
        #expect((button.image != nil) == (label == .dismiss))
        #expect(button.accessibilityLabel() == (label == .more ? "3 more" : "Dismiss"))
        #expect(button.keyEquivalent.isEmpty && button.acceptsFirstMouse(for: nil))
    }
}
