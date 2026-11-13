@testable import FabricAppRole
import AppKit
import FabricUI
import Testing

/// The window's form sheets (New Room, Add People, Report, the room preview…) are sheet windows named by their title,
/// so VoiceOver announces what opened (`SheetWindow`; AppKit leaves an attached sheet unnamed). No window is shown.
@MainActor
@Suite(.serialized)
struct FormSheetNameTests {
    /// A form sheet titled by its form is a sheet window that answers that title as its accessibility title and label,
    /// and one given no title answers its controller's.
    @Test func formSheetIsASheetWindowNamedByItsTitle() {
        // Arrange
        let preview = NSViewController()
        preview.view = NSView(frame: CGRect(x: 0, y: 0, width: 480, height: 400))
        let report = NSViewController()
        report.view = NSView(frame: CGRect(x: 0, y: 0, width: 480, height: 400))
        report.title = "Report Message"

        // Act
        let titled = MainWindowController.formSheet(for: preview, titled: "Conversation Preview")
        let untitled = MainWindowController.formSheet(for: report, titled: nil)

        // Assert
        #expect(titled is SheetWindow)
        #expect(titled.accessibilityTitle() == "Conversation Preview")
        #expect(titled.accessibilityLabel() == "Conversation Preview")
        #expect(untitled is SheetWindow)
        #expect(untitled.accessibilityTitle() == "Report Message")
    }
}
