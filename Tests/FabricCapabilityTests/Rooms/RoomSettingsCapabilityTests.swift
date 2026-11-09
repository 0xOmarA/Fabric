import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Room settings through the app as it ships (PLAN W15.2; trace row CAP-room-settings): Alice signs in through the
/// window and changes a room's name and topic from its details' Settings tab; Bob is a nio client in the room. The
/// changes are read in the room's state at tuwunel and in its history as Bob's nio reads it; the reverse, Bob renaming
/// the room, shows in Alice's room list.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomSettingsCapabilityTests {
    /// Alice renames her room in the Settings tab's Name and Photo sheet and changes its topic in Edit Topic: tuwunel's
    /// state holds both from her, Bob's nio reads both in the room's history, both saves report applied, and the room
    /// list shows the new name.
    @Test func roomSettingsNameAndTopicReachNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", topic: "Weekly", members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let tab = try await app.openSettings()

            // Act
            try await app.edit(.name, to: "Plans 2026", in: tab)
            let named = tab.model.state
            try await app.edit(.topic, to: "Quarterly planning", in: tab)
            let topical = tab.model.state
            try await app.settle("the new name in the list") { (try? app.listTitle(of: room)) == "Plans 2026" }

            // Assert
            let state = try await scenario.server.state(of: room, as: bob.account)
            let history = try await bob.stateHistory(in: room)
            let name = state.latest("m.room.name")
            let topic = state.latest("m.room.topic")
            #expect(name?.string("name") == "Plans 2026")
            #expect(name?.sender == alice.userID)
            #expect(topic?.string("topic") == "Quarterly planning")
            #expect(topic?.sender == alice.userID)
            #expect(history.all("m.room.name").values("name") == ["Plans", "Plans 2026"])
            #expect(history.all("m.room.topic").values("topic") == ["Weekly", "Quarterly planning"])
            guard case .saved(let nameResults) = named, case .saved(let topicResults) = topical else {
                Issue.record("the saves ended \(named) and \(topical)")
                return
            }
            #expect(nameResults.map(\.change) == [.name("Plans 2026")])
            #expect(nameResults.map(\.outcome) == [.applied])
            #expect(topicResults.map(\.change) == [.topic("Quarterly planning")])
            #expect(topicResults.map(\.outcome) == [.applied])
        }
    }

    /// Bob renames the room from nio: Alice's room list shows the new name.
    @Test func renameFromNioShowsInTheRoomList() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("the room listed under its name") { (try? app.listTitle(of: room)) == "Plans" }

            // Act
            try await bob.rename(room, to: "Plans 2026")
            try await app.settle("the new name in the list") { (try? app.listTitle(of: room)) == "Plans 2026" }

            // Assert
            #expect(try app.listTitle(of: room) == "Plans 2026")
        }
    }
}
