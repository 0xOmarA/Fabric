import AppKit
import FabricComponents
import Testing

/// The row host keeps the visible transcript and its accessibility cells in step.
@MainActor
struct TranscriptCellGalleryTests {
    /// The marker over an accessibility cell keeps the underlying row's hit surface and names offscreen content.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func offscreenCellKeepsItsDescriptionAndPassesClicks(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let element = MessageAccessibilityCell()
        let cell = MessageCellView(frame: .zero, element: element, identifier: NSUserInterfaceItemIdentifier("message-cell"))
        let row = TranscriptRowChrome(frame: CGRect(x: 0, y: 0, width: 260, height: 48))
        row.wantsLayer = true
        let label = NSTextField(labelWithString: "We can review the changes at noon.")
        label.frame = CGRect(x: 20, y: 14, width: 220, height: 20)
        row.addSubview(label)
        row.installChrome(below: label)
        row.addSubview(cell)

        // Act
        element.placeholderLabel = label.stringValue
        element.placeholderHelp = "Message in the conversation"
        cell.frame = row.bounds
        row.showSelectionChrome(focused: true, highlighted: true, fill: .quaternaryLabelColor, accent: .systemBlue, focus: .systemBlue)
        let image = try #require(ComponentGallery.bitmap(size: row.frame.size, appearance: appearance) { _ in row })
        // Assert
        #expect(element.accessibilityRole() == .cell)
        #expect(element.accessibilityLabel() == label.stringValue)
        #expect(element.accessibilityHelp() == "Message in the conversation")
        #expect(element.accessibilityChildren()?.isEmpty == true)
        #expect(cell.hitTest(CGPoint(x: 10, y: 10)) == nil)
        #expect(element.frame == row.bounds)
        try TranscriptOverlayGalleryTests.write(image, name: "transcript-cell", appearance: appearance)
    }
}
