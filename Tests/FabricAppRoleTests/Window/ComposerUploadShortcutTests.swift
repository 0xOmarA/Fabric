import AppKit
import FabricAppRole
import FabricTestScratchTesting
import Testing

/// The file upload shortcut reaches the active room's existing attachment picker.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerUploadShortcutTests {
    /// Command-O chooses a file and adds a chip without sending.
    @Test func uploadOpensTheExistingFilesChooser() async throws {
        // Arrange
        let open = try await ComposerFocusRealWindowTests.launch()
        let surface = open.controller.pane.composerSurface
        let file = URL(filePath: "/tmp/keyboard-attachment.txt")
        var chooserUses: [Bool] = []
        surface.choose = { visual, _, chosen in
            chooserUses.append(visual)
            chosen([file])
        }
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
            windowNumber: open.window.windowNumber, context: nil, characters: "o",
            charactersIgnoringModifiers: "o", isARepeat: false, keyCode: 31))

        // Act
        let handled = open.window.performKeyEquivalent(with: event)
        let attachments = open.controller.pane.composer?.attachments
        await open.close()

        // Assert
        #expect(handled)
        #expect(chooserUses == [false])
        #expect(attachments == [.file(file)])
    }
}
