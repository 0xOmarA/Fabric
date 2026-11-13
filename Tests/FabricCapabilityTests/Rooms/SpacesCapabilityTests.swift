import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Spaces and their rooms through the app as it ships (PLAN W15.2; trace rows CAP-spaces and CAP-space-rooms): Alice
/// signs in through the window, creates a space and a room inside one, and browses a space to join its rooms; Bob is a
/// nio client of the same server. What she made is read in the space's state and hierarchy at tuwunel and in its
/// history as Bob's nio reads it; the reverse, Bob's space, shows in the window's spaces rail and scopes the list.
///
/// Breakages (recorded 2026-11-09), one per test: Create Space unwired from the window's commands (the app comes to rest
/// before the sheet); New Group or Room told the account may not add rooms to the chosen space (the room is created
/// outside it, so no child or parent event); the space scope's query listing every room (the list never narrows); and
/// Browse Conversations unwired from the details' commands (the app comes to rest before the browser).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SpacesCapabilityTests {
    /// Alice creates a space through Create Space and adds Bob: tuwunel's state holds a room of type `m.space` she
    /// created under her name, Bob's nio is invited and reads the space's creation in its history once he joined, and
    /// the spaces rail lists the space.
    @Test(arguments: HomeserverKind.allCases) func createSpaceFromCreateSpaceReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)

            // Act
            let space = try await app.createRoom(NewRoomTyping(name: "Guild", people: [bob.user], isSpace: true))
            try await app.settle("the space in the rail") { (try? app.session.rail.displayed.contains { $0.id == space }) == true }

            // Assert
            let invited = try await bob.invitedRooms()
            let joined = try await bob.join(space.rawValue)
            let history = try await bob.stateHistory(in: space)
            let state = try await scenario.server.state(of: space, as: bob.account)
            let create = state.latest("m.room.create")
            #expect(invited.contains(space.rawValue))
            #expect(joined == space)
            #expect(history.latest("m.room.create")?.string("type") == "m.space")
            #expect(create?.string("type") == "m.space")
            #expect(create?.sender == alice.userID)
            #expect(state.latest("m.room.name")?.string("name") == "Guild")
            #expect(state.latest("m.room.encryption") == nil)
        }
    }

    /// With her space chosen in the rail, Alice creates a room through New Group or Room, which offers adding it to the
    /// space: tuwunel's space holds her `m.space.child` naming the room and lists the room in its hierarchy, the room
    /// holds its `m.space.parent`, and Bob's nio reads the child event in the space's history.
    @Test(arguments: HomeserverKind.allCases) func createRoomInAChosenSpaceListsItAsTheSpacesChildAtTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let space = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Guild", members: [bob.account], isSpace: true))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.chooseSpace(space)

            // Act
            let room = try await app.createRoom(NewRoomTyping(name: "Design"))

            // Assert
            let spaceState = try await scenario.server.state(of: space, as: bob.account)
            let roomState = try await scenario.server.state(of: room, as: alice)
            let children = try await scenario.server.children(of: space, as: bob.account)
            let history = try await bob.stateHistory(in: space).all("m.space.child")
            let child = spaceState.latest("m.space.child", stateKey: room.rawValue)
            #expect(child?.sender == alice.userID)
            #expect(child?.strings("via") == [scenario.server.serverName])
            #expect(roomState.all("m.space.parent").first?.stateKey == space.rawValue)
            #expect(children == [room])
            #expect(history.map(\.stateKey) == [room.rawValue])
            #expect(history.map(\.sender) == [alice.userID])
        }
    }

    /// Bob's space, with one of the rooms Alice is in as its child, shows in the window's spaces rail under its name, and
    /// choosing it scopes the room list to that room.
    @Test(arguments: HomeserverKind.allCases) func spaceFromNioShowsInTheRailAndScopesTheList(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let space = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Guild", members: [alice], isSpace: true))
            let design = try await bob.createRoom(named: "Design", members: [alice])
            let elsewhere = try await bob.createRoom(named: "Elsewhere", members: [alice])
            try await scenario.server.addChild(design, to: space, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("every room listed") {
                let listed = Set((try? app.session.listModel.content.items.map(\.id)) ?? [])
                return listed.isSuperset(of: [design, elsewhere])
            }

            // Act
            try await app.chooseSpace(space)
            try await app.settle("the list scoped to the space") {
                (try? app.session.listModel.content.items.map(\.id).contains(elsewhere)) == false
            }

            // Assert
            let session = try app.session
            let index = session.rail.displayed.firstIndex { $0.id == space }
            #expect(index.flatMap(session.rail.title(at:)) == "Guild")
            #expect(session.listModel.content.items.map(\.id) == [design])
        }
    }

    /// Alice, a member of Bob's space only, browses it from Space Details › Browse Conversations and joins its room from
    /// the room's row: tuwunel holds her join of the room, Bob's nio reads it in the room's history, and the window
    /// lists the room.
    @Test(arguments: HomeserverKind.allCases) func browseSpaceJoinsItsRoomAtTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let space = try await scenario.server.createRoom(
                as: bob.account, CapabilityRoomSetup(name: "Guild", joinRule: .publicRoom, members: [alice], isSpace: true))
            let design = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Design", joinRule: .publicRoom))
            try await scenario.server.addChild(design, to: space, as: bob.account)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.chooseSpace(space)
            let page = try await app.browse(space)

            // Act
            try await app.pressRowButton(FormsCopy.join, ofRoomNamed: "Design", in: page)
            try await app.settle("the room joined and listed") {
                page.model.state.joined.contains(design) && (try? app.session.listModel.content.items.contains { $0.id == design }) == true
            }

            // Assert
            let member = try await scenario.server.membership(of: alice.userID, in: design, as: bob.account)
            let history = try await bob.stateHistory(in: design).all("m.room.member", stateKey: alice.userID.rawValue)
            #expect(member?.string("membership") == "join")
            #expect(member?.sender == alice.userID)
            #expect(history.values("membership") == ["join"])
        }
    }
}
