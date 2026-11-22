import AppKit
import FabricAppRole
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Testing

/// The file upload shortcut reaches the active room's existing attachment picker.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerUploadShortcutTests {
    /// Command-O chooses a file only when the current composer accepts attachments.
    @Test(arguments: [true, false])
    func uploadOpensTheExistingFilesChooser(_ editable: Bool) async throws {
        // Arrange
        let open = try await ComposerFocusRealWindowTests.launch()
        let surface = open.controller.pane.composerSurface
        let composer = try #require(open.controller.pane.composer)
        composer.textView.isEditable = editable
        let file = try TestScratch.folder().appending(path: "keyboard-attachment.txt")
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
        let attachments = composer.attachments
        let focused = open.window.firstResponder === composer.textView
        await open.close()

        // Assert
        #expect(handled)
        #expect(chooserUses == (editable ? [false] : []))
        #expect(attachments == (editable ? [.file(file)] : []))
        #expect(focused == editable)
    }
}
