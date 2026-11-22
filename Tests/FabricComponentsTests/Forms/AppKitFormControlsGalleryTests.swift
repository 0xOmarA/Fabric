import AppKit
import FabricComponents
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// Exercises the form switch and the default action's exterior focus in the AppKit controls.
@MainActor
@Suite(.scratchDirectory)
struct AppKitFormControlsGalleryTests {
    /// The native controls keep their measurements and treatment while focused, held or disabled.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func controlsKeepTheirMeasuredFaces(appearance: ComponentGalleryAppearance, enabled: Bool) throws {
        // Arrange
        let button = ContentButtonView(
            .title("Try Again", .systemFont(ofSize: 13, weight: .semibold)),
            metrics: ContentButtonMetrics(height: 24, radius: 6, padding: 12, outlineWidth: 1)
        ) { _, state, available in
            ContentButtonColours(
                fill: available && state == .pressed ? .selectedContentBackgroundColor : .controlBackgroundColor,
                ink: .labelColor, focus: .controlAccentColor, opacity: available ? 1 : 0.45
            )
        }
        let toggle = FormSwitchControl(palette: FormSwitchPalette(
            on: .systemGreen, off: .controlBackgroundColor, edge: .secondaryLabelColor,
            ink: .white, disabled: .controlBackgroundColor
        ))
        let feedback = NSStackView()
        let words = NSTextField(labelWithString: "The server didn't respond.")
        let mark = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) ?? NSImage())
        FormFeedbackStyle.refusal.install(in: feedback, mark: mark, words: words, action: button)
        let column = AppKitFormLayout.column([toggle, feedback], spacing: 12)

        // Act
        button.isEnabled = enabled
        button.setHovered(true)
        button.highlight(true)
        button.showsExteriorFocus = enabled
        toggle.isEnabled = enabled
        toggle.state = enabled ? .on : .off
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 350, height: 80), appearance: appearance) { _ in column })
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let name = "fabric-forms-2-controls-\(appearance)-\(enabled).png"
        try png.write(to: TestScratch.folder().appending(path: name))

        // Assert
        #expect(toggle.intrinsicContentSize == CGSize(width: 54, height: 30))
        #expect(button.intrinsicContentSize.height == 24)
        #expect(button.faceState == (enabled ? .pressed : .rest))
        #expect(button.alignmentRectInsets.top == (enabled ? 5 : 0))
        #expect(feedback.arrangedSubviews == [mark, words, button])
        #expect(feedback.customSpacing(after: words) == 8)
    }
}
