import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Creating rooms and direct conversations through the app as it ships (PLAN W15.2; trace rows CAP-create-room and
/// CAP-direct-chat): Alice signs in through the window and creates through File › New Group or Room and File › New
/// Message; Bob is a nio client of the same server. What she made is read where Bob sees it (his invite in nio's sync,
/// her events in the room's history as nio reads it once he joined, the room's state at tuwunel) and where tuwunel keeps
/// it for her (the address, `m.direct`), and the window shows the new room.
///
/// Breakages (recorded 2026-11-09), one per test: with the window's creator sending no address (`RoomFormBackends`'s
/// request without `room_alias_name`), Bob's join through the address is refused with `M_NOT_FOUND`; with File › New
/// Message unwired from the window's commands, the app comes to rest before the direct chat is shown.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomCreationCapabilityTests {
    /// Alice names a room, opens it to anyone under an address, adds Bob and presses Create: Bob's nio is invited, joins
    /// through the address and reads her invite and her name in the room's history; at tuwunel the address resolves to
    /// the room and its state holds her name, topic, public join rule, canonical address and encryption; the window
    /// shows the room under its name.
    @Test(arguments: HomeserverKind.allCases) func createRoomFromNewGroupOrRoomReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let address = scenario.server.ownName("plans")
            let alias = "#\(address):\(scenario.server.serverName)"
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)

            // Act
            let room = try await app.createRoom(NewRoomTyping(name: "Plans", topic: "Weekly planning", address: address, people: [bob.user]))

            // Assert
            let invited = try await bob.invitedRooms()
            let joined = try await bob.join(alias)
            let history = try await bob.stateHistory(in: room)
            let state = try await scenario.server.state(of: room, as: bob.account)
            let resolved = try await scenario.server.resolve(alias: alias, as: bob.account)
            let bobsInvite = history.all("m.room.member", stateKey: bob.user.rawValue).first
            #expect(invited.contains(room.rawValue))
            #expect(joined == room)
            #expect(bobsInvite?.string("membership") == "invite")
            #expect(bobsInvite?.sender == alice.userID)
            #expect(history.latest("m.room.name")?.string("name") == "Plans")
            #expect(history.latest("m.room.name")?.sender == alice.userID)
            #expect(resolved == room)
            #expect(state.latest("m.room.create")?.sender == alice.userID)
            #expect(state.latest("m.room.name")?.string("name") == "Plans")
            #expect(state.latest("m.room.topic")?.string("topic") == "Weekly planning")
            #expect(state.latest("m.room.join_rules")?.string("join_rule") == "public")
            #expect(state.latest("m.room.canonical_alias")?.string("alias") == alias)
            #expect(state.latest("m.room.encryption")?.string("algorithm") == "m.megolm.v1.aes-sha2")
            #expect(try app.session.shownRoom == room)
            #expect(try app.listTitle(of: room) == "Plans")
        }
    }

    /// Alice starts a direct conversation with Bob from New Message: tuwunel holds an encrypted room she created, Bob's
    /// membership there an invite marked direct, and her `m.direct` lists the room under him; Bob's nio is invited and,
    /// once he joined, reads her direct invite in the room's history; the window shows the conversation, listed as
    /// direct.
    @Test(arguments: HomeserverKind.allCases) func directMessageFromNewMessageReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)

            // Act
            let room = try await app.startDirectMessage(with: bob.user)
            try await app.settle("the direct chat listed as direct") {
                (try? app.session.listModel.content.items.first { $0.id == room }?.directness) == .direct
            }

            // Assert
            let state = try await scenario.server.state(of: room, as: alice)
            let direct = try await scenario.server.directChats(of: alice)
            let invited = try await bob.invitedRooms()
            let joined = try await bob.join(room.rawValue)
            let invite = try await bob.stateHistory(in: room).all("m.room.member", stateKey: bob.user.rawValue).first
            let bobsMember = state.member(bob.user)
            #expect(state.latest("m.room.create")?.sender == alice.userID)
            #expect(bobsMember?.string("membership") == "invite")
            #expect(bobsMember?.flag("is_direct") == true)
            #expect(state.latest("m.room.encryption")?.string("algorithm") == "m.megolm.v1.aes-sha2")
            #expect(direct[bob.user.rawValue] == [room])
            #expect(invited.contains(room.rawValue))
            #expect(joined == room)
            #expect(invite?.string("membership") == "invite")
            #expect(invite?.sender == alice.userID)
            #expect(invite?.flag("is_direct") == true)
            #expect(try app.session.shownRoom == room)
        }
    }
}
