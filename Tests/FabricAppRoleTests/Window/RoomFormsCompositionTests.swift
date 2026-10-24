import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The room forms Room Info and a profile open (ES 1.8.1): Invite queues `sync.membership` invites and suggests people
/// through DC 14.6's people search, a profile names the user by the profile lookup, Report sends the server's report
/// request, and the space explorer lists a space's children from `/hierarchy` (read back from the store
/// and from the requests the wire saw).
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct RoomFormsCompositionTests {
    /// Room Info's Invite People opens the invite form; inviting someone queues their invitation on the room's lane, and
    /// someone already joined is answered as a member at once.
    @Test func inviteFormQueuesTheInvitationAndKnowsMembers() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.perform(.roomInfo)
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        (open.window.inspector.shown as? RoomInfoController)?.invite(nil)
        guard case .invite(let model) = open.window.form?.kind else {
            Issue.record("the invite form is not shown")
            return
        }

        // Act
        model.invite("@bob:fabric.test, @alice:fabric.test")
        try await open.scene.waitForIntent("sync.membership", of: open.account.key, feed: open.session.surface.feed)
        await open.scene.settle {
            if case .finished = model.state { true } else { false }
        }
        let state = model.state
        await open.close()

        // Assert
        guard case .finished(let results) = state else {
            Issue.record("the invitations did not finish")
            return
        }
        #expect(results.map(\.user) == [try UserId("@bob:fabric.test"), AppScene.alice])
        #expect(results.map(\.outcome) == [.invited, .alreadyMember])
    }

    /// The account's searches report FTS5 damage to the account's owner (DC 14.8, CR-W6-3): while the app owns the
    /// account (once the launch acquired it), damage a query met is committed as the rebuild request of the table family
    /// it read.
    @Test func searchDamageIsRecordedByTheAccountsOwner() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let owned = await open.session.surface.owner.runtime() != nil

        // Act
        let recording = await open.session.surface.searchDamage.record(.directories)
        await open.close()

        // Assert
        #expect(owned)
        #expect(recording == .requested)
    }

    /// The invite form's suggestions run the account's people search over the server: a pasted user ID nobody shares a
    /// room with is looked up with `GET /profile/{userId}` after the user directory found nobody, and is suggested with
    /// the display name the server gave.
    @Test func inviteFormSuggestsAPastedUserIdThroughTheProfileLookup() async throws {
        // Arrange
        let stranger = try UserId("@stranger:remote.test")
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.post, "/_matrix/client/v3/user_directory/search", status: 200, body: #"{"limited":false,"results":[]}"#)
        open.scene.transport.answer(.get, "/_matrix/client/v3/profile/@stranger:remote.test", status: 200, body: #"{"displayname":"Stranger"}"#)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.perform(.roomInfo)
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        (open.window.inspector.shown as? RoomInfoController)?.invite(nil)
        guard case .invite(let model) = open.window.form?.kind else {
            Issue.record("the invite form is not shown")
            return
        }

        // Act
        model.suggestions.search(InviteModel.lastEntry(in: "@bob:fabric.test @stranger:remote.test"))
        await open.scene.settle {
            if case .found = model.suggestions.state { true } else { false }
        }
        let state = model.suggestions.state
        let paths = open.scene.transport.paths
        await open.close()

        // Assert
        #expect(state == .found(people: [PersonResult(user: stranger, displayName: UserText("Stranger"), source: .profile)], serverFailure: nil))
        #expect(paths.contains("/_matrix/client/v3/user_directory/search"))
        #expect(paths.contains("/_matrix/client/v3/profile/@stranger:remote.test"))
    }

    /// A profile opens with the user's ID and then names the user by the display name the profile lookup found, the ID
    /// under it.
    @Test func profileNamesTheUserByTheLookedUpDisplayName() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200, body: #"{"displayname":"Alice Liddell"}"#)

        // Act
        open.window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.scene.settle { (open.window.inspector.shown as? UserProfileController)?.nameField.stringValue == "Alice Liddell" }
        let profile = open.window.inspector.shown as? UserProfileController
        let name = profile?.nameField.stringValue
        let id = profile?.idField.stringValue
        await open.close()

        // Assert
        #expect(name == "Alice Liddell")
        #expect(id == AppScene.alice.rawValue)
    }

    /// A profile's Report User sends the server's report request for that user and ends `sent` when the server takes it.
    @Test func reportUserSendsTheReportRequest() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.post, "/_matrix/client/v3/users/@alice:fabric.test/report", status: 200, body: "{}")
        open.window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.scene.settle { open.window.inspector.shown is UserProfileController }
        (open.window.inspector.shown as? UserProfileController)?.report(nil)
        guard case .report(let model) = open.window.form?.kind else {
            Issue.record("the report form is not shown")
            return
        }

        // Act
        model.send(reason: "Spam")
        await open.scene.settle { model.state == .sent }
        await open.close()

        // Assert
        #expect(model.state == .sent)
        #expect(open.scene.transport.paths.contains("/_matrix/client/v3/users/@alice:fabric.test/report"))
    }

    /// Room Info of a space offers Explore Space, whose explorer lists the space's children from `/hierarchy` and marks
    /// the ones the account joined.
    @Test func spaceExplorerListsTheChildrenOfTheSpace() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0])
        let space = try RoomId("!space:fabric.test")
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy", status: 200,
            body: #"{"rooms":[{"room_id":"!space:fabric.test","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[],"room_type":"m.space"},{"room_id":"!room0:fabric.test","name":"Room 0","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[]},{"room_id":"!other:fabric.test","name":"Other","num_joined_members":5,"world_readable":true,"guest_can_join":false,"children_state":[]}]}"#)
        open.session.show(space, anchor: .liveEnd, thread: .main)
        open.window.perform(.roomInfo)
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        let info = try #require(open.window.inspector.shown as? RoomInfoController)

        // Act
        info.explore(nil)
        guard case .spaceExplorer(let model) = open.window.form?.kind else {
            Issue.record("the space explorer is not shown")
            return
        }
        await open.scene.settle { model.state.activity == .idle && (!model.state.children.isEmpty || model.state.notice != nil) }
        let state = model.state
        await open.close()

        // Assert
        #expect(info.buttons.contains(.explore))
        #expect(state.notice == nil)
        #expect(state.children.map(\.id) == [open.rooms[0], try RoomId("!other:fabric.test")])
        #expect(state.children.map(\.joined) == [true, false])
    }
    /// Room Info's settings read guest access from the room's `m.room.guest_access` (only `can_join` lets guests in), and
    /// saving the guest-access switch queues the `m.room.guest_access` state event on the room's lane (`guest_access.md`).
    @Test func roomSettingsReadGuestAccessAndQueueItsChange() async throws {
        // Arrange
        let guestRoom = try RoomId("!guests:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join(
                [SceneRoom(room: guestRoom, name: "Guests", state: [SceneState(type: "m.room.guest_access", content: #"{"guest_access":"can_join"}"#)])],
                in: account.key)
        }
        let forms = open.session.surface.forms

        // Act
        let allowingRoom = await forms.currentSettings(of: guestRoom)
        let closedRoom = await forms.currentSettings(of: open.rooms[0])
        let outcome = await forms.settings.apply(.guests(.notAllowed), in: guestRoom)
        try await open.scene.waitForIntent("sync.setState", of: open.account.key, feed: open.session.surface.feed)
        let commands = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> [SetStateCommand] in
            var found: [SetStateCommand] = []
            for id in try snapshot.query(SetStateIntents.all, NoBindings()).compactMap({ try? IntentID(bytes: $0) }) {
                if case .found(let payload) = try IntentRecords.payload(of: id, as: SetStateKind.self, in: snapshot) {
                    found.append(payload.command)
                }
            }
            return found
        }
        await open.close()

        // Assert
        guard case .settings(let allowing) = allowingRoom, case .settings(let refusing) = closedRoom else {
            Issue.record("the settings were not read")
            return
        }
        #expect(allowing.guests == .allowed)
        #expect(refusing.guests == .notAllowed)
        #expect(outcome == .applied)
        #expect(commands.map(\.room) == [guestRoom])
        #expect(commands.map(\.eventType.rawValue) == ["m.room.guest_access"])
        #expect(commands.map(\.content) == [JSONObject(members: [JSONObject.Member(key: "guest_access", value: "forbidden")])])
    }
}

/// The queued `sync.setState` intents, in creation order.
private enum SetStateIntents: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = 'sync.setState' ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}
