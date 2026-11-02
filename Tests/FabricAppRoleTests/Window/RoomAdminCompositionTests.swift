import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Room administration through the production composition (W12.1, W12.2, W14.10; R022, R023, R052, R058, R060): Room
/// Info's settings read a restricted room as it is and write join rules and history visibility as the spec names them,
/// `/topic` refuses an overlong topic, the space explorer orders a space's rooms by the spec, lists each once and joins
/// through its edge's servers, and Add to Space queues the space's child and the room's parent.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomAdminCompositionTests {
    /// The scene's space.
    static let space = try! RoomId("!space:fabric.test")
    /// Power levels in which the account is an admin.
    static let ownPower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)

    /// A restricted room reads as restricted with its space and is offered version 11's five rules; saving
    /// `knock_restricted` queues the whole join rules event with the space kept in `allow`.
    @Test func roomSettingsReadARestrictedRoomAndWriteKnockRestrictedWithItsAllowList() async throws {
        // Arrange
        let rule = SceneState(type: "m.room.join_rules", content: #"{"join_rule":"restricted","allow":[{"type":"m.room_membership","room_id":"!space:fabric.test"}]}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [rule]])
        let forms = open.session.surface.forms
        let room = open.rooms[0]

        // Act
        let reading = await forms.currentSettings(of: room)
        let offered = await forms.joinRules(of: room)
        let outcome = await forms.settings.apply(.joinRule(.knockRestricted([Self.space])), in: room)
        let commands = try await open.payloads(of: SetStateKind.self, count: 1).map(\.command)
        await open.close()

        // Assert
        guard case .settings(let settings) = reading else {
            Issue.record("the settings were not read")
            return
        }
        #expect(settings.joinRule == .restricted([Self.space]))
        #expect(offered == [.invite, .publicRoom, .knock, .restricted, .knockRestricted])
        #expect(outcome == .applied)
        #expect(commands.map(\.eventType.rawValue) == ["m.room.join_rules"])
        #expect(commands.map(\.content) == [["join_rule": "knock_restricted", "allow": [["type": "m.room_membership", "room_id": "!space:fabric.test"]]]])
    }

    /// Each stored history visibility reads as its choice (an unknown value and a room without the event as shared,
    /// `history_visibility.md`), and each choice is sent as `m.room.history_visibility` under the empty state key with
    /// the spec's word.
    @Test func roomSettingsReadAndSendEachHistoryVisibility() async throws {
        // Arrange
        let stored = ["invited", "joined", "shared", "world_readable", "org.example.later"].map { word in
            [SceneState(type: "m.room.history_visibility", content: #"{"history_visibility":"\#(word)"}"#)]
        }
        let open = try await OpenWindow.launch(rooms: 6, state: Dictionary(uniqueKeysWithValues: stored.enumerated().map { ($0.offset, $0.element) }))
        let forms = open.session.surface.forms

        // Act
        var read: [RoomHistory] = []
        for room in open.rooms {
            if case .settings(let settings) = await forms.currentSettings(of: room) {
                read.append(settings.history)
            }
        }
        var outcomes: [RoomSettingOutcome] = []
        for history in [RoomHistory.invited, .joined, .shared, .worldReadable] {
            outcomes.append(await forms.settings.apply(.history(history), in: open.rooms[5]))
        }
        let commands = try await open.payloads(of: SetStateKind.self, count: 4).map(\.command)
        await open.close()

        // Assert
        #expect(read == [.invited, .joined, .shared, .worldReadable, .shared, .shared])
        #expect(outcomes == Array(repeating: .applied, count: 4))
        #expect(commands.map(\.eventType.rawValue) == Array(repeating: "m.room.history_visibility", count: 4))
        #expect(commands.map(\.stateKey.rawValue) == ["", "", "", ""])
        #expect(
            commands.map(\.content) == [
                ["history_visibility": "invited"], ["history_visibility": "joined"], ["history_visibility": "shared"],
                ["history_visibility": "world_readable"],
            ])
    }

    /// `/topic` with a topic one character over the limit ends refused as too long and records no state write, and the
    /// window's sentence names the limit.
    @Test func slashTopicOverTheLimitIsRefusedWithTooLong() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let surface = open.session.surface
        let slash = RoomSlashCommands(user: surface.account.userId, commands: surface.commands, readers: surface.readers, settings: surface.forms.settings)
        let topic = UserText(String(repeating: "t", count: RoomTopicLimit.maximum + 1))

        // Act
        let outcome = await slash.setTopic(topic, in: open.rooms[0])
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(outcome == .refused(.topicTooLong(maximum: 1_000)))
        #expect(!kinds.contains(SetStateKind.id.rawValue))
        #expect(RoomCopy.refusal(.topicTooLong(maximum: 1_000)) == "A topic can have at most 1000 characters.")
    }

    /// The explorer lists the space's rooms depth-first in the spec's order (a valid `order` first, then timestamps,
    /// then room IDs; an order over 50 characters counts as none), a room the server repeats as a grandchild once, and a
    /// join carries the `via` of the edge that listed the room; a room the response lists without an edge joins through
    /// the space's stored edge.
    @Test func spaceExplorerOrdersByTheSpecListsEachRoomOnceAndJoinsThroughTheEdgesVia() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, space: "Team", spaceChildren: [0])
        let long = String(repeating: "a", count: 51)
        let edge = { (child: String, order: String?, timestamp: Int, via: String) in
            let ordered = order.map { #","order":"\#($0)""# } ?? ""
            return #"{"type":"m.space.child","state_key":"\#(child)","sender":"@alice:fabric.test","origin_server_ts":\#(timestamp),"content":{"via":[\#(via)]\#(ordered)}}"#
        }
        let room = { (id: String, children: [String]) in
            #"{"room_id":"\#(id)","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[\#(children.joined(separator: ","))]}"#
        }
        let rooms = [
            room("!space:fabric.test", [
                edge("!late:fabric.test", nil, 2, #""late.org""#), edge("!sub:fabric.test", "b", 9, #""sub.org""#),
                edge("!first:fabric.test", "a", 9, #""one.org","two.org""#), edge("!long:fabric.test", long, 1, #""long.org""#),
            ]),
            room("!first:fabric.test", []), room("!late:fabric.test", []), room("!long:fabric.test", []),
            room("!sub:fabric.test", [edge("!late:fabric.test", nil, 1, #""grand.org""#), edge("!grand:fabric.test", nil, 1, #""grand.org""#)]),
            room("!grand:fabric.test", []), room("!room0:fabric.test", []),
        ]
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy", status: 200, body: #"{"rooms":[\#(rooms.joined(separator: ","))]}"#)
        await open.waitUntilOwned()
        let spaces = open.session.surface.admin.spaces

        // Act
        let answer = await spaces.children(of: Self.space, after: nil)
        guard case .page(let page) = answer else {
            Issue.record("the explorer's page was not read: \(answer)")
            await open.close()
            return
        }
        let joins = [await spaces.join(page.children[0]), await spaces.join(page.children[page.children.count - 1])]
        let memberships = try await open.payloads(of: MembershipKind.self, count: 2)
        await open.close()

        // Assert
        #expect(
            page.children.map(\.id.rawValue) == [
                "!first:fabric.test", "!sub:fabric.test", "!grand:fabric.test", "!late:fabric.test", "!long:fabric.test", "!room0:fabric.test",
            ])
        #expect(page.children.map { $0.via.map(\.rawValue) } == [["one.org", "two.org"], ["sub.org"], ["grand.org"], ["grand.org"], ["long.org"], ["fabric.test"]])
        #expect(joins == [.queued, .queued])
        #expect(memberships.map(\.action) == [.join(via: [try ServerName("one.org"), try ServerName("two.org")]), .join(via: [try ServerName("fabric.test")])])
    }

    /// Add to Space queues the space's `m.space.child` for the room and the room's canonical `m.space.parent`, each as a
    /// shared-document edit on its own lane; a room added to itself is refused with nothing queued.
    @Test func addRoomToSpaceQueuesTheChildAndTheParent() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower]]) { scene, account in
            try await scene.join(
                [SceneRoom(room: try RoomId("!team:fabric.test"), name: "Team Two", children: [try RoomId("!room0:fabric.test")], state: [Self.ownPower])],
                in: account.key)
        }
        let team = try RoomId("!team:fabric.test")
        let placing = open.session.surface.admin.spacePlacement

        // Act
        let itself = await placing.place(team, in: team)
        let placed = await placing.place(open.rooms[0], in: team)
        let edits = try await open.payloads(of: SharedDocumentEditKind<UserDocuments>.self, count: 2).map(\.edit.edit)
        await open.close()

        // Assert
        #expect(itself == .refused(.spaceInItself))
        #expect(placed == .queued(.written(.canonical)))
        let server = try ServerName("fabric.test")
        #expect(
            edits == [
                .spaceChild(space: team, child: open.rooms[0], .set(try SpaceChildFields(via: [server], order: nil, suggestion: .notSuggested))),
                .spaceParent(child: open.rooms[0], parent: team, .set(try SpaceParentFields(via: [server], canonical: .canonical))),
            ])
    }
}
