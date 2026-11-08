import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The details in the production window (DESIGN.md 3.13.1): View › Show Details (⌥⌘I) opens the shown conversation's
/// details in their form and closes them when open.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct DetailsCompositionTests {
    /// A room opens the details sheet (560 pt wide, with About and Members), a one-to-one conversation the profile panel
    /// in the right card naming the other person, a space its sheet from Space Details… with no Members tab, and with no
    /// conversation shown nothing opens; ⌥⌘I again closes what is open.
    @Test func detailsOpenInTheirFormPerKind() async throws {
        // Arrange
        let carol = try UserId("@carol:fabric.test")
        let direct = try RoomId("!carol-direct:fabric.test")
        let space = try RoomId("!space:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0]) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: RoomLinksCompositionTests.directChatResponse(direct, with: carol))
        }
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == direct && $0.directness == .direct } }
        let window = open.window

        // Act
        try await open.show(open.rooms[0])
        await open.scene.settle { window.headerFacts != nil }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let roomForm = window.details.form
        let roomTabs = window.details.sheet?.content.tabs
        let roomWidth = window.details.sheetWindow?.contentLayoutRect.width
        window.perform(.toggleInspector)
        let closedRoom = window.details.form
        try await open.show(direct)
        await open.scene.settle { window.headerFacts?.joinedMembers.count == 2 }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let directForm = window.details.form
        let directInspector = window.inspector.content
        let rightCardShown = window.split.isRightCardShown
        window.perform(.toggleInspector)
        let closedDirect = window.details.form
        let rightCardAfter = window.split.isRightCardShown
        window.showSpaceDetails(space)
        await open.commandsSettled()
        let spaceForm = window.details.form
        let spaceTabs = window.details.sheet?.content.tabs
        window.perform(.toggleInspector)
        open.session.showNoRoom()
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let nothingShown = window.details.form
        await open.close()

        // Assert
        #expect(roomForm == .sheet)
        #expect(roomTabs?.prefix(2) == [.about, .members])
        #expect(roomWidth == 560)
        #expect(closedRoom == DetailsForm.none)
        #expect(directForm == .panel)
        #expect(directInspector == .profile(carol))
        #expect(rightCardShown)
        #expect(closedDirect == DetailsForm.none)
        #expect(!rightCardAfter)
        #expect(spaceForm == .sheet)
        #expect(spaceTabs?.contains(.members) == false)
        #expect(nothingShown == DetailsForm.none)
    }
}
