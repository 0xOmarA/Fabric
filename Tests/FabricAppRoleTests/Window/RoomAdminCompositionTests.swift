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
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Synchronization
import Testing

/// Room administration through the production composition (W12.1, W12.2, W14.10; R022, R023, R052, R058, R060): Room
/// Info's settings read a restricted room as it is and write join rules and history visibility as the spec names them,
/// `/topic` refuses an overlong topic, the space explorer orders a space's rooms by the spec, lists each once and joins
/// through its edge's servers, and Add to Space queues the space's child and the room's parent. A test reads the commands
/// it recorded once the owner imported every command recorded so far (`untilEveryRecordedCommandIsImported()`), so a
/// command that was never recorded fails it at once instead of being waited for.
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
        open.scene.transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/", status: 200, body: #"{"event_id":"$state:fabric.test"}"#)
        let forms = open.session.surface.forms
        let room = open.rooms[0]

        // Act
        let reading = await forms.currentSettings(of: room)
        let offered = await forms.joinRules(of: room)
        let outcome = await open.scene.settled { await forms.settings.apply(.joinRule(.knockRestricted([Self.space])), in: room) }
        try await open.untilEveryRecordedCommandIsImported()
        let commands = try await open.recordedPayloads(of: SetStateKind.self).map(\.command)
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
        let room = open.rooms[5]
        let transport = open.scene.transport
        let forms = open.session.surface.forms

        // Act
        var read: [RoomHistory] = []
        for room in open.rooms {
            if case .settings(let settings) = await forms.currentSettings(of: room) {
                read.append(settings.history)
            }
        }
        var outcomes: [RoomSettingOutcome] = []
        var commands: [SetStateCommand] = []
        let choices: [(RoomHistory, String)] = [(.invited, "invited"), (.joined, "joined"), (.shared, "shared"), (.worldReadable, "world_readable")]
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.history_visibility/"
        for (index, choice) in choices.enumerated() {
            let (history, wireWord) = choice
            let event = "$history-\(index):fabric.test"
            let content = #"{"history_visibility":"\#(wireWord)"}"#
            let echo = #"{"event_id":"\#(event)","type":"m.room.history_visibility","state_key":"","sender":"@me:fabric.test","origin_server_ts":1700000500000,"content":\#(content)}"#
            transport.answer(.put, path, status: 200, body: #"{"event_id":"\#(event)"}"#)
            outcomes.append(await open.scene.settled { await forms.settings.apply(.history(history), in: room) })
            commands.append(contentsOf: try await open.recordedPayloads(of: SetStateKind.self).map(\.command))
            transport.answer(
                .get, "/_matrix/client/v3/sync", status: 200,
                body: #"{"next_batch":"s-history-\#(index)","rooms":{"join":{"\#(room.rawValue)":{"timeline":{"events":[\#(echo)],"limited":false}}}}}"#)
        }
        try await open.untilEveryRecordedCommandIsImported()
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

    /// A room setting the server refuses is said, never counted as applied once queued (second audit S8): the server
    /// refuses the topic's state write with `M_FORBIDDEN`, the change ends with that refusal, and the refused write is
    /// taken off the room's lane, so the next change goes out and is taken.
    @Test func aRefusedRoomSettingIsSaidAndTheNextChangeGoesOut() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let topicPath = "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.topic/"
        open.scene.transport.answerOnce(.put, topicPath, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"You may not change the topic."}"#)
        open.scene.transport.answer(.put, topicPath, status: 200, body: #"{"event_id":"$topic:fabric.test"}"#)
        let forms = open.session.surface.forms
        let room = open.rooms[0]

        // Act
        let refused = await open.scene.settled { await forms.settings.apply(.topic("First"), in: room) }
        let taken = await open.scene.settled { await forms.settings.apply(.topic("Second"), in: room) }
        let puts = open.scene.transport.count(.put, topicPath)
        await open.close()

        // Assert
        #expect(refused == .failed(.connection(.refused(.forbidden))))
        #expect(taken == .applied)
        #expect(puts == 2)
    }

    /// A failed Turn On answers Room Settings and keeps its independent intent available for recovery.
    @Test func aFailedTurnOnKeepsItsIndependentIntent() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower]])
        let room = try #require(open.rooms.first)
        let surface = open.session.surface
        let route = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.encryption/"
        open.scene.transport.answer(.put, route, status: 400, body: #"{"errcode":"M_BAD_JSON"}"#)

        // Act
        let outcome = await open.scene.settled { await surface.forms.settings.apply(.enableEncryption, in: room) }
        let lane = try await surface.readers.read { snapshot throws(StoreFailure) -> StoredLane? in
            guard let failed = try FailedEncryptionChange.failure(in: room, in: snapshot),
                case .found(let header) = try IntentRecords.header(of: failed, in: snapshot)
            else {
                return nil
            }
            return header.lane
        }.value
        await open.close()

        // Assert
        #expect(outcome == .failed(.connection(.refused(.badJson))))
        #expect(lane == .independent)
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
        let spaces = open.session.surface.admin.spaces(access: .member)

        // Act
        let answer = await spaces.children(of: Self.space, after: nil)
        guard case .page(let page) = answer else {
            Issue.record("the explorer's page was not read: \(answer)")
            await open.close()
            return
        }
        // Each join is followed until the store shows the membership or the server refuses it, else until the follow's
        // wait has passed on the scene's clock.
        let first = try checked(0, of: page.children, "the space's rooms")
        let last = try #require(page.children.last, "the space lists no rooms")
        let following = Task { [await spaces.join(first), await spaces.join(last)] }
        for _ in 0..<2 {
            await open.scene.time.advance(by: .seconds(5))
            await open.scene.time.advance(by: .seconds(6))
        }
        let joins = await following.value
        try await open.untilEveryRecordedCommandIsImported()
        let memberships = try await open.recordedPayloads(of: MembershipKind.self)
        await open.close()

        // Assert
        #expect(
            page.children.map(\.id.rawValue) == [
                "!first:fabric.test", "!sub:fabric.test", "!grand:fabric.test", "!late:fabric.test", "!long:fabric.test", "!room0:fabric.test",
            ])
        #expect(page.children.map { $0.via.map(\.rawValue) } == [["one.org", "two.org"], ["sub.org"], ["grand.org"], ["grand.org"], ["long.org"], ["fabric.test"]])
        // The first join is never answered, so it ends queued; the last child is a room the account is already in, whose
        // membership the store holds, so its join ends joined.
        #expect(joins == [.queued, .joined])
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
        try await open.untilEveryRecordedCommandIsImported()
        let edits = try await open.recordedPayloads(of: SharedDocumentEditKind<UserDocuments>.self).map(\.edit.edit)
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

    /// Add to Space records each of its edits on its own document's lane (DC 13.2): the space's child event on the lane
    /// of the space's `m.space.child` for the room, the room's parent event on the lane of its `m.space.parent` for the
    /// space, so each merges in order with other edits of the same document and never waits behind another.
    @Test func addToSpaceRecordsEachEditOnItsDocumentsLane() async throws {
        // Arrange
        let team = try RoomId("!team:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower]]) { scene, account in
            try await scene.join([SceneRoom(room: team, name: "Team Two", children: [try RoomId("!room0:fabric.test")], state: [Self.ownPower])], in: account.key)
        }
        let surface = open.session.surface
        let recorder = RecordingSubmitter(surface.commands)
        let placing = SpacePlacing(user: surface.account.userId, commands: recorder, readers: surface.readers)

        // Act
        let placed = await placing.place(open.rooms[0], in: team)
        let lanes = recorder.commands.map(\.lane)
        await open.close()

        // Assert
        #expect(placed == .queued(.written(.canonical)))
        #expect(
            lanes == [
                .serial(.sharedDocument(.state(team, try EventType("m.space.child"), StateKey(open.rooms[0].rawValue)))),
                .serial(.sharedDocument(.state(open.rooms[0], try EventType("m.space.parent"), StateKey(team.rawValue)))),
            ])
    }

    /// A guest is not offered the directory's bridged networks (`thirdPartyLookup` is not on `guest_access.md`'s list,
    /// ES 1.4.7), while the account's own full-account capabilities are.
    @Test func bridgedNetworksAreOfferedToAFullAccountOnly() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let forms = open.session.surface.forms
        let member = open.session.capabilities.current
        let guest = AccountCapabilities(access: .guest, versions: member.versions)

        // Act
        let offered = forms.bridgedNetworks(for: member)
        let guests = forms.bridgedNetworks(for: guest)
        await open.close()

        // Assert
        guard case .available = offered else {
            Issue.record("the full account was answered \(offered)")
            return
        }
        guard case .needsFullAccount = guests else {
            Issue.record("the guest was answered \(guests)")
            return
        }
    }

    /// A topic another client wrote far over the entry limit is read whole into Room Settings (the limit is about entry;
    /// the display caps it by lines, ES 1.8.1), and saving another setting of that room records that setting alone, never
    /// refused over the topic it did not touch.
    @Test func receivedLongTopicIsStillShownCapped() async throws {
        // Arrange
        let long = String(repeating: "word ", count: 800)
        let topic = SceneState(type: "m.room.topic", content: #"{"topic":"\#(long)"}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower, topic]])
        open.scene.transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/", status: 200, body: #"{"event_id":"$state:fabric.test"}"#)
        let forms = open.session.surface.forms
        let room = open.rooms[0]

        // Act
        let reading = await forms.currentSettings(of: room)
        guard case .settings(let settings) = reading else {
            Issue.record("the settings were not read: \(reading)")
            await open.close()
            return
        }
        let draft = RoomSettings(
            name: "Renamed", topic: settings.topic, joinRule: settings.joinRule, history: settings.history, encrypted: settings.encrypted,
            guests: settings.guests)
        let changes = RoomSettingsModel.changes(from: settings, to: draft)
        var outcomes: [RoomSettingOutcome] = []
        for change in changes {
            outcomes.append(await open.scene.settled { await forms.settings.apply(change, in: room) })
        }
        guard outcomes == [.applied] else {
            Issue.record("saving the name was \(outcomes)")
            await open.close()
            return
        }
        try await open.untilEveryRecordedCommandIsImported()
        let commands = try await open.recordedPayloads(of: SetStateKind.self).map(\.command)
        await open.close()

        // Assert
        #expect(settings.topic == long)
        #expect(settings.topic.count == 4_000)
        #expect(changes == [.name("Renamed")])
        #expect(commands.map(\.eventType.rawValue) == ["m.room.name"])
    }
}

/// Records every command it submits through the account's own submitter, so a test reads the lane each was given.
final class RecordingSubmitter: CommandSubmitter, Sendable {
    /// The account's submitter.
    private let inner: any CommandSubmitter
    /// The commands submitted, in order.
    private let recorded = Mutex<[Command]>([])

    /// A recorder in front of `inner`.
    init(_ inner: any CommandSubmitter) {
        self.inner = inner
    }

    /// The commands submitted so far.
    var commands: [Command] {
        recorded.withLock { $0 }
    }

    /// Records `command` and submits it.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        recorded.withLock { $0.append(command) }
        return try await inner.submit(command)
    }
}
