import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// What a space shows when the rail chooses it, as Slack opens a workspace.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SpaceOpeningCompositionTests {
    /// A space with no conversation joined never keeps another space's conversation: it shows what it offers, or no
    /// conversation where it offers nothing.
    @Test func aSpaceWithNothingJoinedLeavesTheOtherSpacesConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, space: "Work", spaceChildren: [0]) { scene, account in
            try await scene.join(
                [SceneRoom(room: try RoomId("!play:fabric.test"), name: "Play", children: [try RoomId("!unjoined:fabric.test")])], in: account.key)
        }
        await open.scene.settle { open.session.rail.displayed.count == 2 }
        await open.scene.settled { open.window.perform(MenuCommand.space(.one)) }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        let inWork = open.session.shownRoom

        // Act
        await open.scene.settled { open.window.perform(MenuCommand.space(.two)) }
        await open.scene.settle { open.window.spaceBrowserPage != nil || open.session.shownRoom == nil }
        let explores = open.window.spaceBrowserPage != nil
        let inPlay = open.session.shownRoom
        await open.close()

        // Assert
        #expect(inWork == open.rooms[0])
        #expect(explores || inPlay == nil, "\(String(describing: inPlay))")
    }
}
