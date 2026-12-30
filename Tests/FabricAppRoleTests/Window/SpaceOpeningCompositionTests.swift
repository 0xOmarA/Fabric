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
    @Test func anOutsideJumpRevealsTheDestinationAndBackRestoresItsSpace() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2, space: "Work", spaceChildren: [0])
        let space = try RoomId("!space:fabric.test")
        let session = open.session
        let inside = open.rooms[0]
        let outside = open.rooms[1]
        await open.scene.settle { session.rail.displayed.contains { $0.id == space } }
        open.window.perform(MenuCommand.space(.one))
        await open.scene.settle { session.shownRoom == inside && !open.window.timeline.displayed.isEmpty }
        let jump = SearchConversation(
            room: outside, name: "Room 1", mark: .privateRoom, line: .members(2), membership: .joined, encrypted: false)
        open.window.searchField.onOpenConversation(jump, "", false)
        await open.scene.settle { session.shownRoom == outside && session.list.scope == .account }
        #expect(session.list.selectedRoom == outside)
        #expect(session.list.displayed.contains { $0.id == outside })
        open.window.perform(.back)
        await open.scene.settle { session.shownRoom == inside && session.listModel.filter == .space(space) }
        _ = await open.scene.rest()
        #expect(session.list.selectedRoom == inside)
        #expect(!session.list.displayed.contains { $0.id == outside })
        open.window.perform(.forward)
        await open.scene.settle { session.shownRoom == outside && session.list.scope == .account }
        #expect(session.list.selectedRoom == outside)
        await open.close()
    }

    /// A space with no conversation joined never keeps another space's conversation: it shows what it offers, or no
    /// conversation where it offers nothing.
    @Test func aSpaceWithNothingJoinedLeavesTheOtherSpacesConversation() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, space: "Work", spaceChildren: [0]) { scene, account in
            try await scene.join(
                [SceneRoom(room: try RoomId("!play:fabric.test"), name: "Play", children: [try RoomId("!unjoined:fabric.test")])], in: account.key)
        }
        await open.scene.settle { open.session.rail.displayed.count == 2 }
        await open.scene.settled { open.window.perform(MenuCommand.space(.one)) }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        let inWork = open.session.shownRoom

        await open.scene.settled { open.window.perform(MenuCommand.space(.two)) }
        await open.scene.settle { open.window.spaceBrowserPage != nil || open.session.shownRoom == nil }
        let explores = open.window.spaceBrowserPage != nil
        let inPlay = open.session.shownRoom
        await open.close()

        #expect(inWork == open.rooms[0])
        #expect(explores || inPlay == nil, "\(String(describing: inPlay))")
    }
}
