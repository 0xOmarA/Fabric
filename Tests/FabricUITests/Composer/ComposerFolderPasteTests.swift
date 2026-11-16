import AppKit
import FabricUI
import Foundation
import Testing

/// A pasted folder (L7), which cannot be sent as a file, makes no chip, as a dropped folder makes none; before, it made
/// a chip whose send failed as unreadable.
@MainActor
struct ComposerFolderPasteTests {
    /// A folder and a file copied together paste as the file alone; a folder alone pastes no chip.
    @Test func aPastedFolderMakesNoChip() {
        // Arrange
        let pasteboard = ComposerPasteboardTests.TestPasteboard()
        let folder = FileManager.default.temporaryDirectory
        let file = URL(filePath: "/Users/Shared/report.pdf")

        // Act
        pasteboard.board.clearContents()
        pasteboard.board.writeObjects([folder as NSURL, file as NSURL])
        let both = ComposerPasteboard.content(of: pasteboard.board)
        pasteboard.board.clearContents()
        pasteboard.board.writeObjects([folder as NSURL])
        let alone = ComposerPasteboard.content(of: pasteboard.board)

        // Assert
        #expect(both == .attachments([.file(file)]))
        #expect({ if case .attachments = alone { false } else { true } }())
    }
}
