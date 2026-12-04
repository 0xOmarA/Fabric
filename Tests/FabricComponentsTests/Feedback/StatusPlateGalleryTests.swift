import AppKit
import FabricComponents
import Testing

/// C36's quiet, hovered and pressed disclosure and dismissal controls: the disclosure's plate button and the
/// dismissal's icon button.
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
        let ink = NSColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: 0.3)
        let button = Self.button(label, hover: ink)

        // Act
        let resting = button.layer?.backgroundColor?.alpha ?? 0
        Self.hover(button, true)
        let hovering = button.layer?.backgroundColor?.alpha
        button.highlight(true)
        let pressed = button.layer?.backgroundColor?.alpha
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 80, height: 24), appearance: appearance) { _ in button })
        try FrameGalleryPicture.write(bitmap, named: "health-plate-\(label)-\(appearance)")
        button.highlight(false)
        Self.hover(button, false)

        // Assert
        #expect(bitmap.pixelsWide == 160)
        #expect(button.layer?.cornerRadius == 4)
        #expect(resting == 0 && (button.layer?.backgroundColor?.alpha ?? 0) == 0)
        #expect(abs((hovering ?? -1) - 0.3) < 0.01 && abs((pressed ?? -1) - 0.6) < 0.01)
        #expect((button.image != nil) == (label == .dismiss))
        #expect(button.accessibilityLabel() == (label == .more ? "3 more" : "Dismiss"))
        #expect(button.keyEquivalent.isEmpty && button.acceptsFirstMouse(for: nil))
    }

    /// The disclosure's plate button or the dismissal's icon button, named, with `hover` as its plate.
    static func button(_ label: Label, hover: NSColor) -> NSButton {
        switch label {
        case .more:
            let button = StatusPlateButton(hover: { _ in hover })
            button.title = "3 more…"
            button.setAccessibilityLabel("3 more")
            return button
        case .dismiss:
            let button = IconButtonView(
                image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil), label: "Dismiss", shape: IconButtonShape(side: 16, radius: 4),
                colours: IconButtonColours(ink: .labelColor, hover: hover, pressed: hover.withAlphaComponent(hover.alphaComponent * 2)))
            button.reach = .local
            return button
        }
    }

    /// Gives `button` the pointer or takes it away, at once.
    static func hover(_ button: NSButton, _ hovered: Bool) {
        (button as? StatusPlateButton)?.setHovered(hovered)
        (button as? IconButtonView)?.setHovered(hovered, animated: false)
    }
}
