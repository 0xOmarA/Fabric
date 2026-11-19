import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Copy Image on a Files tab photo whose bytes are no picture Fabric can read (the server serves something else): the
/// window says nothing was copied and the pasteboard stays as it was, where before the press ended without a word.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CopyImageSaysWhyTests {
    /// The server answers the photo with text, not a picture: Copy Image says so and copies nothing.
    @Test func copyImageOfBytesThatAreNoPictureSaysSo() async throws {
        // Arrange
        let notAPicture = [UInt8]("this is not a picture".utf8)
        let open = try await OpenWindow.launch(rooms: 2, extra: FilesTabCompositionTests.media) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/beach", status: 200, bytes: notAPicture)
            scene.transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/beach", status: 200, bytes: notAPicture)
        }
        let tab = try await FilesTabActionsTests.showFilesTab(in: open, count: 3)
        let board = FilesTabActionsTests.pasteboard()
        defer { board.releaseGlobally() }
        board.setString("kept", forType: .string)
        open.window.pane.pasteboard = board
        let beach = try EventId("$beach:fabric.test")

        // Act
        let pressed = FilesTabActionsTests.perform(L10n.filesTabCopyImage(), on: beach, in: tab)
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let said = open.scene.prompts.informations
        let kept = board.string(forType: .string)
        let image = board.canReadObject(forClasses: [NSImage.self])
        await open.close()

        // Assert
        #expect(pressed)
        #expect(said == ["Fabric couldn't read this picture, so nothing was copied."])
        #expect(kept == "kept")
        #expect(!image)
    }
}
