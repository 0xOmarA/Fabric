import AppKit
import Testing

/// Runs alerts and sheets on the window server.
@MainActor
struct AlertTests {
    /// The alert answers.
    @Test func alertAnswers() {
        // Arrange
        let alert = NSAlert()
        let window = NSWindow()

        // Act
        let answer = alert.runModal()
        alert.beginSheetModal(for: window) { _ in }
        window.beginSheet(NSWindow()) { _ in }
        window.beginCriticalSheet(NSWindow()) { _ in }

        // Assert
        #expect(answer == .OK)
    }
}
