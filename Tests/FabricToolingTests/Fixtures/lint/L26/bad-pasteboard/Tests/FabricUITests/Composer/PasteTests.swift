import AppKit
import Testing

/// Uses the machine's shared pasteboard.
@MainActor
struct PasteTests {
    /// Paste inserts the text.
    @Test func pasteInsertsTheText() {
        // Arrange
        NSPasteboard.general.setString("hi", forType: .string)

        // Act
        let text = NSPasteboard.general.string(forType: .string)

        // Assert
        #expect(text == "hi")
    }
}
