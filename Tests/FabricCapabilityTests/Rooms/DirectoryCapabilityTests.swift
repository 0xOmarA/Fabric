import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The room directory through the app as it ships (PLAN W15.2; trace row CAP-directory): Alice signs in through the
/// window, searches Join Room's directory and joins from a row; Bob is a nio client who listed the room. The listing is
/// compared with the directory entry tuwunel serves, and the join is read in the room's state at tuwunel and in its
/// history as Bob's nio reads it.
///
/// Breakage (recorded 2026-11-09): with the directory's Join sending a knock, the app comes to rest before the room is
/// joined.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DirectoryCapabilityTests {
    /// Alice searches the directory for Bob's listed room: the page lists it with the name, topic, member count and join
    /// rule tuwunel's directory serves; its row's Join joins her at tuwunel, Bob's nio reads her join, the row says
    /// Joined and the window lists the room.
    @Test(arguments: HomeserverKind.allCases) func directorySearchListsTheServersRoomAndJoinsIt(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let name = scenario.server.ownName("Lounge")
            let room = try await scenario.server.createRoom(
                as: bob.account, CapabilityRoomSetup(name: name, topic: "Open chat", listed: true, joinRule: .publicRoom))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let page = try await app.openDirectory()

            // Act
            try await app.search(name, in: page)
            let listed = page.model.state.rooms.filter { $0.id == room }
            let preview = try await app.preview(ofRoomNamed: name, in: page)
            let offered = preview.actionButton.title
            await app.act { CapabilityApp.press(preview.actionButton) }
            try await app.settle("the room joined and listed") {
                (try? app.session.listModel.content.items.contains { $0.id == room }) == true
            }

            // Assert
            let entry = try await scenario.server.publicRooms(matching: name, as: bob.account).filter { $0.room == room }
            let member = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            let history = try await bob.stateHistory(in: room).all("m.room.member", stateKey: alice.userID.rawValue)
            let listedNames = listed.map { $0.name?.revealForDisplay() }
            let listedTopics = listed.map { $0.topic?.revealForDisplay() }
            #expect(offered == FormsCopy.join)
            #expect(entry.count == 1)
            #expect(listed.map(\.id) == entry.map(\.room))
            #expect(listedNames == entry.map(\.name))
            #expect(listedTopics == entry.map(\.topic))
            #expect(listed.map(\.memberCount) == [1])
            #expect(listed.map(\.joinRule) == [.public])
            #expect(entry.map(\.joinRule) == ["public"])
            #expect(member?.string("membership") == "join")
            #expect(member?.sender == alice.userID)
            #expect(history.values("membership") == ["join"])
        }
    }
}
