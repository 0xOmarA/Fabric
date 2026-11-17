import AppKit
@testable import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The header's Join pressed when there is no call to join any more (it ended between the header's drawing and the
/// press): the window says the call ended, where before the press only redrew the header.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct JoinPillSaysWhyTests {
    /// Join on a conversation with no call says "This call has ended." and opens nothing.
    @Test func joinWithNoCallLeftSaysItEnded() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window

        // Act
        window.pressJoin()
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let said = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(said == ["This call has ended."])
    }
}
